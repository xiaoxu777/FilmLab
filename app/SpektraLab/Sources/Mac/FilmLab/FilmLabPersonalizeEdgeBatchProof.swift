// Check copy: --filmlab-edge-batch-proof DIR --filmlab-edge-batch-frames "a,b,c" --filmlab-proof-root ROOT.
import Foundation
import ImageIO

@MainActor
enum FilmLabPersonalizeEdgeBatchProof {
    private typealias Proof = FilmLabPersonalizeEdgeOnlyProof
    private typealias Failure = Proof.Failure
    private static var started = false

    private struct Item: Encodable {
        let prefix: String
        let expectedFrameNumber: Int
        var sourceName: String?
        var originalSize: PixelSize?
        var sourcePictureSize: PixelSize?
        var visiblePictureSize: PixelSize?
        var frameNumber: Int?
        var appliesFilm: Bool?
        var usesEdgeOnly: Bool?
        var state: String?
        var fileName: String?
        var pixelSize: PixelSize?
        var largerInBothDimensions: Bool?
        var fullSize: Bool?
        var reason: String?
    }

    private struct Report: Encodable {
        struct Recipe: Encodable {
            let format, size, colour: String
        }
        var passed = false
        var reason: String?
        let edits = "Proof edits stay in this throw-away check copy. Recipients start with Film Emulation on and Film Edge off."
        var recipe: Recipe?
        var items: [Item] = []
    }

    static func start(_ model: AppServices, output out: FilmLabPersonalizeEdgeOnlyProof.Output) {
        guard !started else { return }
        started = true
        Task {
            var report = Report()
            do { try await run(model, output: out, report: &report) }
            catch { report.reason = error.localizedDescription }
            Proof.finish(report, success: report.passed, output: out)
        }
    }

    private static func run(_ model: AppServices, output: Proof.Output, report: inout Report) async throws {
        let dir = output.dir
        let prefixes = FilmLabCheckArgs.value("--filmlab-edge-batch-frames")?
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? []
        guard prefixes.count == 3, prefixes.allSatisfy({ !$0.isEmpty }) else {
            throw Failure("Supply three file-name prefixes with --filmlab-edge-batch-frames.")
        }
        report.items = prefixes.enumerated().map { Item(prefix: $0.element, expectedFrameNumber: 12 + $0.offset) }
        let store = MacLibraryUI.store(model)
        let photos = try await Proof.catalogPhotos(prefixes, in: store, until: Date().addingTimeInterval(45))
        let photoIDs = photos.map(\.id)
        guard Set(photoIDs).count == 3, let first = photoIDs.first else {
            throw Failure("The prefixes must select three distinct catalog photos.")
        }
        for (i, photo) in photos.enumerated() { report.items[i].sourceName = photo.fileName }

        // Develop's multi-photo entry creates missing frames and opens the first in one operation.
        try output.validate(photos, in: store)
        try await store.openInDevelop(photoIDs, focus: first)
        let deadline = Date().addingTimeInterval(60)
        var ids: [LibraryFrame.ID] = []
        repeat {
            ids = photoIDs.compactMap { photoID in store.images.first { $0.id == photoID }?.develop?.frameID }
            if ids.count == photoIDs.count { break }
            try await Task.sleep(for: .milliseconds(100))
        } while Date() < deadline
        guard ids.count == 3, Set(ids).count == 3, let firstID = ids.first else {
            throw Failure("Develop did not create three distinct catalog frames.")
        }
        for (i, id) in ids.enumerated() {
            guard let frame = model.library.frame(id), frame.allowsEdgeOnly else {
                throw Failure("Edge-only is unavailable for " + photos[i].fileName)
            }
            report.items[i].originalSize = frame.originalSize
        }
        let session = try await Proof.session(for: firstID, in: model)
        guard await FilmLabPersonalizeCheck.settle(session, frameID: firstID, developedWith: model),
              let source = session.frame else { throw Failure("The first Develop frame did not settle.") }

        // The recipients start as an ordinary import leaves them: film ON, edge off. `putOnOthers` must turn their
        // film off itself (只加片边 in a batch), so the proof does not.
        for id in ids.dropFirst() {
            let prepare: (inout FrameEdit) -> Void = { edit in
                edit.setAppliesFilm(true)
                edit.filmEdge.active = false
            }
            if let open = model.openSession(id) { open.change(prepare) }
            else { model.library.update(id) { prepare(&$0.edit) } }
        }
        session.change { edit in
            edit.setAppliesFilm(false)
            edit.resolveFilmOffEdge(eligible: true)
            edit.filmEdge.take(format: .f135, stockID: edit.params.filmStock)
            edit.setFilmEdgeActive(true)
            edit.filmEdge.frameNumber = 12
        }
        guard FilmLabPersonalizeBatchRow.putOnOthers(session.edit, from: source, ids: ids, model: model) else {
            throw Failure("Apply to Others found no recipients.")
        }

        let pasteDeadline = Date().addingTimeInterval(60)
        repeat {
            for (i, id) in ids.enumerated() {
                guard let frame = model.library.frame(id) else { continue }
                report.items[i].frameNumber = frame.edit.filmEdge.frameNumber
                report.items[i].appliesFilm = frame.edit.appliesFilm
                report.items[i].usesEdgeOnly = frame.usesEdgeOnly(frame.edit)
            }
            if report.items.allSatisfy({ $0.frameNumber == $0.expectedFrameNumber && $0.appliesFilm == false && $0.usesEdgeOnly == true }) {
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        } while Date() < pasteDeadline
        guard report.items.allSatisfy({ $0.frameNumber == $0.expectedFrameNumber && $0.appliesFilm == false && $0.usesEdgeOnly == true }) else {
            throw Failure("Timed out waiting for edge-only frames 12, 13, 14.")
        }
        try await model.library.checkpoint()
        try await export(ids, model: model, in: dir, report: &report)
    }

    private static func export(_ ids: [LibraryFrame.ID], model: AppServices, in dir: URL, report: inout Report) async throws {
        var recipe = ExportRecipe()
        recipe.format = .jpeg
        recipe.size = .full
        recipe.colour = .sRGB
        report.recipe = Report.Recipe(format: recipe.format.rawValue, size: recipe.size.title, colour: recipe.colour.rawValue)
        let service = Proof.exporter(for: model.library, in: model)
        let work = dir.appendingPathComponent(".edge-batch-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        defer {
            if service.isExporting { service.stop() }
            service.clear()
            try? FileManager.default.removeItem(at: work)
        }

        for (i, id) in ids.enumerated() {
            guard let frame = model.library.frame(id) else { continue }
            let made = service.prepared(frame, recipe)
            report.items[i].sourcePictureSize = made.plan.edgeOnly?.picture
            if let crop = EdgeOnlyComposite.export(made.plan, frame: frame)?.sourceCrop {
                report.items[i].visiblePictureSize = PixelSize(width: Int(crop.width), height: Int(crop.height))
            }
            report.items[i].fullSize = !made.fromPreview && !made.plan.isCapped && !made.plan.unavailable && made.plan.decodeLongEdge == nil
        }
        Proof.$staging.withValue(work) { service.start(ids, recipe: recipe) }
        let deadline = Date().addingTimeInterval(600)
        while service.isExporting && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        let timedOut = service.isExporting
        if timedOut { service.stop() }
        guard let batch = service.batch, batch.items.map(\.id) == ids else { throw Failure("The export did not start with all three frames in order.") }
        for (i, item) in batch.items.enumerated() {
            report.items[i].fileName = item.fileName
            switch item.state {
            case .done:
                report.items[i].state = "done"
                do {
                    guard let file = item.file, file.standardizedFileURL.path.hasPrefix(work.path + "/") else {
                        throw Failure("The export did not produce a staged JPEG.")
                    }
                    let destination = dir.appendingPathComponent(file.lastPathComponent)
                    try FileManager.default.moveItem(at: file, to: destination)
                    guard let source = CGImageSourceCreateWithURL(destination as CFURL, nil),
                          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                          let width = props[kCGImagePropertyPixelWidth] as? Int,
                          let height = props[kCGImagePropertyPixelHeight] as? Int else {
                        throw Failure("Could not read the exported JPEG dimensions.")
                    }
                    report.items[i].pixelSize = PixelSize(width: width, height: height)
                    if let picture = report.items[i].visiblePictureSize {
                        report.items[i].largerInBothDimensions = width > picture.width && height > picture.height
                    }
                    if item.cappedFrom != nil { report.items[i].fullSize = false }
                } catch { report.items[i].reason = error.localizedDescription }
            case .failed(let reason), .notSaved(let reason):
                if case .failed = item.state { report.items[i].state = "failed" }
                else { report.items[i].state = "notSaved" }
                report.items[i].reason = reason
            case .stopped: report.items[i].state = "stopped"
            case .waiting: report.items[i].state = "waiting"
            case .running: report.items[i].state = "running"
            }
        }
        report.passed = !timedOut && report.items.allSatisfy {
            $0.state == "done" && $0.reason == nil && $0.fullSize == true && $0.largerInBothDimensions == true
        }
        if !report.passed {
            report.reason = timedOut ? "The export batch timed out." : "The batch did not produce three Full JPEGs larger than their visible source crops."
        }
    }
}
