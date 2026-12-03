// Release check copy only. The production workers report the branch that supplied their pixels.
// Each rendered artifact must have decoder evidence from that job (including the facts in a RAW proxy).
import Darwin
import Foundation
import ImageIO
import UIKit

final class RawE2ETrace: @unchecked Sendable {
    static let shared: RawE2ETrace? = FilmLabCheckCopy.isOne && CommandLine.arguments.contains(RawE2ECheck.flag) ? .init() : nil

    struct Delivery {
        var decoder: String?
        var via: String?
        var digital: Bool
        var source: URL
        var isRAW: Bool
        var stock: String?
        var stamp: String
        var job: UUID
    }

    private struct State {
        var tiles: [URL: [Int: String]] = [:]
        var decoded: [UUID: (version: String, via: String)] = [:]
        var delivered: [UUID: Delivery] = [:]
        var exports: [UUID: UUID] = [:]
    }
    private let state = Locked(State())

    func tile(_ url: URL, edge: Int, source: String) {
        state.withLock { $0.tiles[url.standardizedFileURL, default: [:]][edge] = source }
    }
    func tileSource(_ url: URL, edge: Int) -> String? { state.withLock { $0.tiles[url.standardizedFileURL]?[edge] } }

    func decoded(_ job: UUID, version: String, via: String) {
        let decoder = version.lowercased().hasPrefix("libraw") ? version : "Apple CIRAWFilter " + version
        state.withLock { $0.decoded[job] = (decoder, via) }
    }

    func delivered(_ job: RenderJob, source: URL, isRAW: Bool, digital: Bool, stamp: String, film: ParamValue?) {
        state.withLock { s in
            let decode = s.decoded[job.id]
            s.delivered[job.id] = Delivery(decoder: decode?.version, via: decode?.via, digital: digital,
                                           source: source, isRAW: isRAW, stock: film?.stringValue, stamp: stamp, job: job.id)
            if job.kind == .export { s.exports[job.frameID] = job.id }
        }
    }
    func delivery(_ job: UUID) -> Delivery? { state.withLock { $0.delivered[job] } }
    func beginExport(_ frame: UUID) { _ = state.withLock { $0.exports.removeValue(forKey: frame) } }
    func export(_ frame: UUID) -> Delivery? { state.withLock { s in s.exports[frame].flatMap { s.delivered[$0] } } }
}

private struct RawCheckError: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

enum RawE2ECheck {
    static let flag = "--raw-e2e-check"
    // Running the default stock last also leaves its kept develop in the project.
    private static let baseStages = ["import", "tile", "film_off", "film_on_named", "film_on", "export", "film_on_system", "export_system"]
    /// `--raw-e2e-ev-sweep`: the default stock again, LibRaw, at a film exposure of −4, −2 and +2 EV and with the
    /// balanced meter on, so a dark frame's look can be told apart from its decode (raw9). Check copies only, like the
    /// rest of this file.
    static let sweepFlag = "--raw-e2e-ev-sweep"
    private static let sweepStages = ["film_on_ev+0", "film_on_ev-4", "film_on_ev-2", "film_on_ev+2", "film_on_ae"]
    private static var stages: [String] {
        CommandLine.arguments.contains(sweepFlag) ? baseStages + sweepStages : baseStages
    }
    private struct Stage: Codable {
        var status = "PASS"
        var reason: String?
        var seconds: Double?
        var artifact: String?
        var size: PixelSize?
        var plannedSize: PixelSize?
        var exifOrientation: Int?
        var effectiveOrientation: Int?
        var source: String?
        var decoder: String?
        var requestedDecoder: String?
        var systemFallbackRecipe: String?
        var stock: String?
        var job: UUID?
        /// The new frame's 胶片曝光 as import made it (`RawDarkness`: above 0 only for a very dark RAW).
        var filmExposureEV: Double?
        /// The darkness measure's own reading of the file (`RawDarkness.inputMedianEV`), taken for every RAW in a check
        /// whatever its preview, so the Core Image and LibRaw routes are both seen.
        var filmInputMedianEV: Double?
    }
    private struct Row: Codable {
        let file: String
        var becameFrame = false
        var frameID: UUID?
        var isRAW: Bool?
        var originalSize: PixelSize?
        var previewSize: PixelSize?
        var cameraLensLine: String?
        var exposureLine: String?
        var copiedOriginal: String?
        var stages: [String: Stage] = [:]
    }
    private struct Report: Codable {
        var project: String
        var rows: [Row] = []
        var error: String?
        var timedOut = false

        mutating func fillMissing(_ reason: String) {
            for i in rows.indices {
                for stage in stages where rows[i].stages[stage] == nil {
                    rows[i].stages[stage] = Stage(status: "FAIL", reason: reason)
                }
            }
        }
        func write(_ out: URL) throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(self).write(to: out.appending(path: "result.json"), options: .atomic)
            func cell(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "\\|").components(separatedBy: .newlines).joined(separator: " ") }
            var lines = ["# RAW end-to-end check", "", "Project: " + project, ""]
            if let error { lines += ["Run failed: " + error, ""] }
            lines += ["| File | " + stages.joined(separator: " | ") + " |", "|" + Array(repeating: "---|", count: stages.count + 1).joined()]
            for row in rows {
                let cells = stages.map { key in
                    guard let stage = row.stages[key] else { return "FAIL (unreached)" }
                    let details = [stage.reason, stage.decoder, stage.stock, stage.size.map { "\($0.width)×\($0.height)" },
                                   stage.filmExposureEV.map { String(format: "胶片曝光 %+.1f", $0) },
                                   stage.filmInputMedianEV.map { String(format: "median %+.2f EV", $0) },
                                   stage.seconds.map { String(format: "%.2f s", $0) }].compactMap { $0 }
                    return cell(([stage.status] + details).joined(separator: " · "))
                }
                lines.append("| " + ([cell(row.file)] + cells).joined(separator: " | ") + " |")
            }
            try (lines.joined(separator: "\n") + "\n").write(to: out.appending(path: "summary.md"), atomically: true, encoding: .utf8)
        }
    }

    // Only immutable value snapshots cross to the watchdog. It also fires if a synchronous UI/engine call wedges.
    private static let latest = Locked<(URL, Report)?>(nil)
    private static func done(_ code: Int32, _ message: String) -> Never {
        FileHandle.standardError.write(Data(("RAW-E2E " + message + "\nRAW-E2E DONE\n").utf8))
        _exit(code)
    }
    static func arm() {
        // Home attaches after process launch. Charge that startup time to the same deadline.
        var proc = kinfo_proc()
        var length = MemoryLayout.size(ofValue: proc)
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        var remaining = 900.0
        if sysctl(&mib, 4, &proc, &length, nil, 0) == 0, length > 0 {
            let start = proc.kp_proc.p_un.__p_starttime
            if start.tv_sec > 0 {
                remaining -= max(0, Date().timeIntervalSince1970 - Double(start.tv_sec) - Double(start.tv_usec) / 1e6)
            }
        }
        arm(deadline: .now() + max(0, remaining))
    }

    private static func arm(deadline: DispatchTime) {
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: deadline) {
            let reason = "15-minute overall timeout"
            if let (out, snapshot) = latest.withLock({ $0 }) {
                var report = snapshot
                report.error = reason
                report.timedOut = true
                report.fillMissing(reason)
                do { try report.write(out) } catch { done(124, reason + "; " + error.localizedDescription) }
            }
            done(124, reason)
        }
    }

    @MainActor static func run(_ model: AppServices, projectParent: URL) async {
        let fm = FileManager.default
        guard let folder = FilmLabCheckArgs.value(flag), !folder.hasPrefix("--"),
              let dest = FilmLabCheckArgs.value("--out"), !dest.hasPrefix("--")
        else { done(2, "usage: --raw-e2e-check FOLDER --out OUTDIR") }
        let input = URL(fileURLWithPath: folder, isDirectory: true).resolvingSymlinksInPath()
        let out = URL(fileURLWithPath: dest, isDirectory: true).resolvingSymlinksInPath()
        let project = projectParent.appending(path: "raw-e2e", directoryHint: .isDirectory)
        var report = Report(project: project.path)
        do {
            guard input.standardizedFileURL != out.standardizedFileURL else { throw RawCheckError("Input and output directories coincide") }
            try fm.createDirectory(at: out, withIntermediateDirectories: true)
            guard try fm.contentsOfDirectory(atPath: out.path).isEmpty else { throw RawCheckError("Output directory must be empty: " + out.path) }
        } catch { done(2, error.localizedDescription) }
        latest.withLock { $0 = (out, report) }
        do {
            let files = try fm.contentsOfDirectory(at: input, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
                .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) != false }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            report.rows = files.map { Row(file: $0.lastPathComponent) }
            latest.withLock { $0 = (out, report) }
            guard !files.isEmpty else { throw RawCheckError("No input files in " + input.path) }
            await model.macLibrary.start()
            // The window may already own start(). Its second caller returns before launch restores the last source.
            while !model.macLibrary.sourceStatus.ready { try await Task.sleep(for: .milliseconds(40)) }
            var source: MacSource?
            for (i, file) in files.enumerated() {
                let dir = out.appending(path: file.lastPathComponent, directoryHint: .isDirectory)
                var frame: LibraryFrame?
                var gridRow: MacImage?
                var row = report.rows[i]
                for key in stages {
                    var stage = Stage()
                    let start = ProcessInfo.processInfo.systemUptime
                    report.rows[i].stages[key] = Stage(status: "FAIL", reason: "15-minute deadline during " + key)
                    latest.withLock { $0 = (out, report) }
                    do {
                        switch key {
                        case "import":
                            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
                            frame = try await adopt(file, model, projectParent: projectParent, source: &source, row: &row, gridRow: &gridRow)
                            stage.filmExposureEV = frame?.edit.params.exposureCompensationEV
                            stage.filmInputMedianEV = await Task.detached(priority: .utility) { RawDarkness.inputMedianEV(file) }.value
                        case "tile":
                            guard let gridRow else { throw RawCheckError("No catalog grid row") }
                            try await tile(gridRow.url, dir: dir, stage: &stage)
                        default:
                            guard let frame else { throw RawCheckError("No adopted RAW frame with a copied original") }
                            guard model.darkroom.makesPictures else { throw RawCheckError("Native engine unavailable") }
                            // Exercise the same process setting AppSettings publishes, without writing
                            // the check copy's preferences (even the hard timeout can exit mid-job).
                            let originalChoice = RawDecoderChoice.current
                            let choice: RawDecoderChoice = key.hasSuffix("_system") ? .system : .libraw
                            RawDecoderChoice.current = choice
                            defer { RawDecoderChoice.current = originalChoice }
                            stage.requestedDecoder = choice.rawValue
                            var edit = frame.edit
                            // Keep as-shot readings and exposure facts published by earlier jobs.
                            if let current = model.library.frame(frame.id) {
                                edit.decode = current.edit.decode
                                edit.rawExposureFacts = current.edit.rawExposureFacts
                            }
                            edit.setAppliesFilm(key != "film_off")
                            if key == "film_on_named" {
                                let named = edit.params.filmStock == "kodak_ektar_100" ? "kodak_portra_400" : "kodak_ektar_100"
                                guard StockCatalog.shared.stock(named) != nil else { throw RawCheckError("Stock unavailable: " + named) }
                                edit.params.load(film: named)
                            }
                            if key.hasPrefix("film_on_ev"), let ev = Double(key.dropFirst("film_on_ev".count)) {
                                edit.params.exposureCompensationEV = ev
                                AEMethod.custom.apply(to: &edit.params)
                            } else if key == "film_on_ae" {
                                AEMethod.metered(.balanced).apply(to: &edit.params)
                            }
                            stage.stock = edit.appliesFilm ? edit.params.filmStock : nil
                            if choice == .system {
                                stage.systemFallbackRecipe = RawExposure.fallbackWord(frame.developSource, settings: edit.decode)
                            }
                            model.library.update(frame.id) { $0.edit = edit }
                            if key == "export" || key == "export_system" { try await export(frame.id, model, dir, name: key + ".jpg", &stage) }
                            else { try await develop(frame.id, model, dir.appending(path: key + ".png"), &stage) }
                        }
                    } catch {
                        stage.status = "FAIL"
                        stage.reason = error.localizedDescription
                    }
                    stage.seconds = ProcessInfo.processInfo.systemUptime - start
                    row.stages[key] = stage
                    report.rows[i] = row
                    if let actual = source?.url { report.project = actual.path }
                    latest.withLock { $0 = (out, report) }
                }
                // The grid's tile must have the developed picture's shape (a squeezed camera preview passed before).
                if let tile = row.stages["tile"], tile.status != "FAIL", let t = tile.size,
                   let developed = row.stages["film_off"]?.size, t.width > 0, t.height > 0, developed.width > 0, developed.height > 0 {
                    let a = Double(t.width) / Double(t.height), b = Double(developed.width) / Double(developed.height)
                    if abs(a / b - 1) > 0.03 {
                        row.stages["tile"]?.status = "FAIL"
                        row.stages["tile"]?.reason = "tile \(t.width)x\(t.height) is not the shape of the develop \(developed.width)x\(developed.height)"
                        report.rows[i] = row
                    }
                }
                if let frame, !frame.edit.appliesFilm {
                    model.library.update(frame.id) { $0.edit.setAppliesFilm(false) }
                }
            }
        } catch { report.error = error.localizedDescription; report.fillMissing(error.localizedDescription) }
        await model.macLibrary.host.shutdown()
        do { try report.write(out) } catch { done(2, error.localizedDescription) }
        let failed = report.error != nil || report.rows.contains { $0.stages.values.contains { $0.status == "FAIL" } }
        done(failed ? 1 : 0, failed ? "FAIL " + out.path : "PASS " + out.path)
    }

    // This is the New Project / Add Photos copy, followed by the library's own lazy frame adoption.
    @MainActor private static func adopt(_ file: URL, _ model: AppServices, projectParent: URL, source: inout MacSource?,
                                         row: inout Row, gridRow: inout MacImage?) async throws -> LibraryFrame {
        let importer = FilmLabImport.shared
        let previousRun = importer.run
        if let source { importer.add([file], to: source, store: model.macLibrary) }
        else {
            importer.createProject(named: "raw-e2e", items: [file], inPlace: false, directories: [],
                                   grants: [], temporary: [], store: model.macLibrary, router: model.router)
        }
        guard let run = importer.run, run !== previousRun else { throw RawCheckError("Project import did not start") }
        while !run.finished { try await Task.sleep(for: .milliseconds(40)) }
        // open() published the exact source before the copy run finished. Selection belongs to the window.
        if source == nil {
            let opened = FilmLabImportProbe.shared?.openedProjectID
            source = model.macLibrary.sources.first { candidate in
                candidate.id == opened && candidate.kind == .folder &&
                candidate.url.map { sameFile($0.deletingLastPathComponent(), projectParent) } == true
            }
        }
        if let reason = run.problem ?? importer.run?.problem { throw RawCheckError(reason) }
        guard let source, let project = source.url else { throw RawCheckError("Import did not publish the copied project") }
        if model.macLibrary.selectedSourceID != source.id { await model.macLibrary.select(source: source.id) }
        guard model.macLibrary.selectedSourceID == source.id else { throw RawCheckError("Copied project lost its catalog selection") }
        let copied = project.appending(path: row.file)
        guard run.copied == 1, FileManager.default.fileExists(atPath: copied.path), !sameFile(file, copied) else {
            throw RawCheckError("Project import did not install a new copy")
        }
        row.copiedOriginal = copied.path
        await model.macLibrary.loadAll()
        guard let grid = model.macLibrary.images.first(where: { $0.id.source == source.id && sameFile($0.url, copied) }) else {
            throw RawCheckError("Copied file has no library row")
        }
        gridRow = grid
        row.cameraLensLine = [grid.cameraModel, grid.lens].compactMap { $0 }.joined(separator: " · ")
        row.exposureLine = grid.exposure
        let adopted = try await model.macLibrary.frames(for: [grid.id], focus: grid.id)
        guard let id = adopted.frames[grid.id], let made = model.library.frame(id) else { throw RawCheckError("Row has no LibraryFrame") }
        row.becameFrame = true
        row.frameID = id
        row.isRAW = made.isRAW
        row.originalSize = made.originalSize
        row.previewSize = made.previewSize
        guard made.isRAW, made.originalSize.shortEdge > 0, made.previewSize.shortEdge > 0,
              made.developSource.map({ sameFile($0, copied) }) == true else {
            throw RawCheckError("Frame lacks RAW identity, valid dimensions, or the copied develop source")
        }
        return made
    }

    private static func sameFile(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.resolvingSymlinksInPath().path == b.standardizedFileURL.resolvingSymlinksInPath().path
    }

    @MainActor private static func tile(_ url: URL, dir: URL, stage: inout Stage) async throws {
        let edge = 512  // The tracked grid cell's minimum request in MacFileThumb.
        let crops = MacCameraCrops.shared
        let reading: CameraCrop.Reading?
        if let known = crops.known(url) { reading = known } else { reading = await crops.read(url) }
        guard let image = await ThumbnailStore.shared.image(.file(url), maxPixel: edge),
              let cropped = MacCameraCrops.cut(image, reading).cgImage else { throw RawCheckError("Grid thumbnail unavailable") }
        stage.size = PixelSize(width: cropped.width, height: cropped.height)
        stage.source = RawE2ETrace.shared?.tileSource(url, edge: edge)
        try png(cropped, dir.appending(path: "tile.png"))
        stage.artifact = "tile.png"
        guard stage.source != nil else { throw RawCheckError("Grid thumbnail source unobserved") }
    }

    private static func png(_ image: CGImage, _ url: URL) throws {
        guard let dst = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { throw RawCheckError("Cannot create " + url.path) }
        CGImageDestinationAddImage(dst, image, nil)
        guard CGImageDestinationFinalize(dst) else { throw RawCheckError("Cannot write " + url.path) }
    }

    private static func provenance(_ delivery: RawE2ETrace.Delivery?, original: URL?, _ stage: inout Stage) throws {
        guard let delivery else { throw RawCheckError("Engine did not deliver the requested job") }
        stage.job = delivery.job
        stage.decoder = delivery.decoder
        stage.source = delivery.via
        guard delivery.isRAW, let original, sameFile(delivery.source, original) else {
            throw RawCheckError("Delivered job read a different source from the copied RAW")
        }
        guard delivery.digital == (stage.stock == nil), delivery.digital || delivery.stock == stage.stock else {
            throw RawCheckError("Delivered film switch or film_stock differs from the edit")
        }
        guard let decoder = delivery.decoder else { throw RawCheckError("RAW decoder provenance unavailable") }
        if let recipe = stage.systemFallbackRecipe {
            let expected = recipe.isEmpty ? "Apple CIRAWFilter" : "libraw"
            guard decoder.hasPrefix(expected) else { throw RawCheckError("System requested: expected " + expected + ", delivered " + decoder) }
        }
    }

    @MainActor private static func develop(_ id: UUID, _ model: AppServices, _ url: URL, _ stage: inout Stage) async throws {
        let prior = model.library.frame(id)?.developed
        model.develop(id, previewLongEdge: 1024)
        guard let job = model.scheduler.snapshot(frameID: id, where: { $0.kind == .importDevelop && $0.tier == .preview })?.id else {
            throw RawCheckError("Develop did not submit a preview job")
        }
        stage.job = job
        switch await model.scheduler.outcome(of: job) {
        case .failed(let why): throw RawCheckError(why)
        case .cancelled: throw RawCheckError("Develop cancelled")
        case .finished: break
        }
        // The scheduler may finish before the encoder publishes the kept picture on the main actor.
        guard let delivery = RawE2ETrace.shared?.delivery(job) else { throw RawCheckError("No engine delivery for the finished develop") }
        if case .failure(let error)? = await model.darkroom.awaitPreviewWrite(job) {
            throw RawCheckError("Writing kept develop: \(error)")
        }
        let until = ProcessInfo.processInfo.systemUptime + 20
        while ProcessInfo.processInfo.systemUptime < until {
            guard let frame = model.library.frame(id) else { break }
            if case .failed(let why) = frame.develop { throw RawCheckError(why) }
            if let kept = frame.shownDevelop, kept != prior, kept.stamp == delivery.stamp, let file = kept.picture.fileURL,
               let src = CGImageSourceCreateWithURL(file as CFURL, nil),
               let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 1024] as CFDictionary) {
                stage.size = PixelSize(width: cg.width, height: cg.height)
                try png(cg, url)
                stage.artifact = url.lastPathComponent
                try provenance(delivery, original: frame.developSource, &stage)
                guard stage.size?.longEdge == 1024 else { throw RawCheckError("Develop did not reach the requested 1024 px") }
                return
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw RawCheckError("No newly published readable develop for this job and stamp")
    }

    @MainActor private static func export(_ id: UUID, _ model: AppServices, _ dir: URL, name: String, _ stage: inout Stage) async throws {
        guard let frame = model.library.frame(id) else { throw RawCheckError("Frame missing before export") }
        let recipe = ExportRecipe(format: .jpeg, size: .full, colour: .sRGB, quality: 95, destination: .files)
        let prep = model.exporter.prepared(frame, recipe)
        stage.plannedSize = prep.plan.output
        guard prep.isRAW, !prep.fromPreview, let original = frame.developSource, let source = prep.source, sameFile(source, original) else {
            throw RawCheckError("Export did not resolve the copied RAW original")
        }
        let run = MacExportRun.shared
        RawE2ETrace.shared?.beginExport(id)
        guard run.start([id], recipe: recipe, folder: dir, exporter: model.exporter) else { throw RawCheckError("Mac export queue refused the frame") }
        while run.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        let line = run.line(for: id)
        guard case .saved(let saved) = line?.state else { throw RawCheckError(line?.problem ?? "Mac export produced no saved file") }
        let file = dir.appending(path: name)
        if !sameFile(saved, file) { try FileManager.default.moveItem(at: saved, to: file) }
        stage.artifact = name
        guard let src = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetType(src) as String? == "public.jpeg",
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 32] as CFDictionary) != nil else { throw RawCheckError("ImageIO could not reopen the exported JPEG") }
        stage.size = PixelSize(width: w, height: h)
        stage.exifOrientation = props[kCGImagePropertyOrientation] as? Int
        stage.effectiveOrientation = stage.exifOrientation ?? 1
        try provenance(RawE2ETrace.shared?.export(id), original: source, &stage)
        if prep.plan.isCapped { throw RawCheckError("Device capped the full-size export at \(w)×\(h)") }
        if stage.size != prep.plan.output { throw RawCheckError("JPEG is \(w)×\(h); full export plan is \(prep.plan.output.text)") }
        if let orientation = stage.effectiveOrientation, orientation != 1 { throw RawCheckError("JPEG has EXIF orientation \(orientation); expected 1") }
    }
}
