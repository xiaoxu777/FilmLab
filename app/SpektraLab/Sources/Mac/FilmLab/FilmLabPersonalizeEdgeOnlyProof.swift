// Check copy: --develop --frame NAME --filmlab-edge-only-proof DIR --filmlab-proof-root ROOT
// Optional: --filmlab-proof-fit fill|whole and --filmlab-proof-recipe-colour srgb|p3.
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Darwin
import os

// ExportService.start constructs its batch with these three arguments. Only the proof task
// supplies a different staging root. The ordinary initializer still owns all other fields.
extension ExportService.Batch {
    init(recipe: ExportRecipe, items: [ExportService.Item], folder: URL?) {
        let target = folder.map { FilmLabPersonalizeEdgeOnlyProof.staging?.appendingPathComponent($0.lastPathComponent) ?? $0 }
        self.init(recipe: recipe, items: items, index: 0, folder: target)
    }
}

enum FilmLabPersonalizeEdgeOnlyProof {
    @TaskLocal static var staging: URL?
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }
    private struct FileInfo: Codable {
        let width, height, bitDepth, fileBytes: Int
        let profile: String?
    }
    private struct Box: Codable {
        let x, y, width, height: Int
        init(_ rect: CGRect) {
            x = Int(rect.minX); y = Int(rect.minY); width = Int(rect.width); height = Int(rect.height)
        }
    }
    private struct Counts: Codable {
        var differingSamples = 0, maxAbsDiff = 0, comparedSamples = 0
        var searchWindow: Box?
        var anchorMatches = 0
        var plannedOriginMatchedAnchors = false
        var firstSearchMatch: Box?
    }
    private struct Report: Codable {
        var passed = false
        var frame: String?, reason: String?, sourceProfile: String?, recipeColour: String?, format: String?
        var fit: String?, sourceCrop: Box?, exactSourceRect: Box?, exactCanvasRect: Box?
        var bare: FileInfo?, edge: FileInfo?, plannedRect: Box?, comparison: Counts?
        /// The picture in the edge file against the ORIGINAL file, decoded on its own (ImageIO, orientation applied,
        /// drawn into 16-bit RGB in the source's profile): what survives of the source, independent of the app.
        var original: Original?
        var finishedCropSuspended = false
    }
    private struct Original: Codable {
        var sourceProfileMatches = false
        var sourceBitDepth: Int?, sourceType: String?, exportProfile: String?
        var comparedSamples = 0, differingSamples = 0, maxAbsDiff = 0, meanAbsDiff = 0.0
        var maxAbsDiff8bitUnits = 0.0
    }

    @MainActor private static var started = false

    // A launch deadline elsewhere calls exit(0), even if it interrupts the proof.
    private static let passed = OSAllocatedUnfairLock(initialState: false)
    static func guardExit() {
        atexit { if !FilmLabPersonalizeEdgeOnlyProof.passed.withLock({ $0 }) { _exit(EXIT_FAILURE) } }
    }

    struct Output {
        let dir, root: URL
        let report: FileHandle

        @MainActor init(_ directory: String) throws {
            let fm = FileManager.default
            guard let path = FilmLabCheckArgs.value("--filmlab-proof-root"), path.hasPrefix("/") else {
                throw Failure("Supply an existing scratch directory with --filmlab-proof-root.")
            }
            let root = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
            guard root.path != "/", (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                throw Failure("The proof root must be an existing scratch directory.")
            }
            let dir = try Self.resolvedDirectory(URL(fileURLWithPath: directory))
            guard dir.path.hasPrefix(root.path + "/") else { throw Failure("The proof output must be inside --filmlab-proof-root.") }
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            guard try fm.contentsOfDirectory(atPath: dir.path).isEmpty else { throw Failure("Use an empty proof output directory.") }
            let file = dir.appendingPathComponent("report.json").path
            let fd = open(file, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY, 0o600)
            guard fd >= 0 else { throw Failure("Could not create a new report.json.") }
            self.dir = dir
            self.root = root
            report = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            try report.write(contentsOf: Data(#"{"passed":false,"reason":"The proof did not finish."}"#.utf8))
        }

        // realpath needs an existing leaf. Resolve its nearest existing directory, refusing dangling links.
        private static func resolvedDirectory(_ url: URL) throws -> URL {
            let fm = FileManager.default
            var ancestor = url
            var missing: [String] = []
            var directory: ObjCBool = false
            while !fm.fileExists(atPath: ancestor.path, isDirectory: &directory) {
                guard ancestor.path != "/", (try? fm.destinationOfSymbolicLink(atPath: ancestor.path)) == nil else {
                    throw Failure("Unavailable proof directory: " + ancestor.path)
                }
                missing.append(ancestor.lastPathComponent)
                ancestor.deleteLastPathComponent()
            }
            guard directory.boolValue else { throw Failure("Expected a directory: " + ancestor.path) }
            return missing.reversed().reduce(ancestor.resolvingSymlinksInPath().standardizedFileURL) {
                $0.appendingPathComponent($1, isDirectory: true)
            }.standardizedFileURL
        }

        @MainActor func validate(_ photos: [MacImage], in store: any MacLibraryData) throws {
            guard let source = store.selectedSource, photos.allSatisfy({ $0.id.source == source.id }),
                  let home = source.previewHome else { throw Failure("The photos need a selected scratch catalog or session.") }
            let path = try Self.resolvedDirectory(home.root).path
            guard (path == root.path || path.hasPrefix(root.path + "/")),
                  home.isThere else {
                throw Failure("The selected catalog or session is outside the scratch root or unavailable: " + path)
            }
            var folder = home.folder
            while folder.path != home.root.path {
                let destination = try Self.resolvedDirectory(folder)
                guard destination.path.hasPrefix(root.path + "/") else {
                    throw Failure("The selected library’s preview directory resolves outside --filmlab-proof-root: " + destination.path)
                }
                folder.deleteLastPathComponent()
            }
        }
    }

    @MainActor static func output(_ directory: String) -> Output {
        do { return try Output(directory) }
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(EXIT_FAILURE)
        }
    }

    @MainActor static func start(_ model: AppServices, output out: Output) {
        guard !started else { return }
        started = true
        Task {
            var report = Report()
            do { try await run(model, output: out, report: &report) }
            catch { report.reason = error.localizedDescription }
            finish(report, success: report.passed, output: out)
        }
    }

    @MainActor static func finish(_ report: some Encodable, success: Bool, output: Output) {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(report)
            try output.report.seek(toOffset: 0)
            try output.report.write(contentsOf: data)
            try output.report.truncate(atOffset: UInt64(data.count))
            try output.report.close()
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(EXIT_FAILURE)
        }
        passed.withLock { $0 = success }
        if let seconds = FilmLabCheckArgs.value("--filmlab-quit-after").flatMap(Double.init),
           seconds.isFinite, seconds >= 0 { return }
        exit(success ? EXIT_SUCCESS : EXIT_FAILURE)
    }

    @MainActor private static func catalogPhoto(_ prefix: String, in store: any MacLibraryData) -> MacImage? {
        store.images.first { $0.fileName.hasPrefix(prefix) }
    }

    @MainActor static func catalogPhotos(_ prefixes: [String], in store: any MacLibraryData, until deadline: Date) async throws -> [MacImage] {
        repeat {
            let matches = prefixes.compactMap { catalogPhoto($0, in: store) }
            if matches.count == prefixes.count { return matches }
            try await Task.sleep(for: .milliseconds(200))
        } while Date() < deadline
        throw Failure("Catalog photos were not found for: " + prefixes.joined(separator: ", "))
    }

    @MainActor static func session(for id: LibraryFrame.ID, in model: AppServices) async throws -> OpenFrameSession {
        let deadline = Date().addingTimeInterval(90)
        while model.openSession(id) == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        guard let session = model.openSession(id) else { throw Failure("The frame session did not open.") }
        return session
    }

    @MainActor static func exporter(for catalog: FrameCatalog, in model: AppServices) -> ExportService {
        let service = ExportService(library: catalog, scheduler: model.scheduler, darkroom: model.darkroom)
        service.film = model.exporter.film
        service.finishedLayers = model.exporter.finishedLayers
        service.cropIsFrame = model.exporter.cropIsFrame
        service.variantNumber = model.exporter.variantNumber
        return service
    }

    @MainActor private static func run(_ model: AppServices, output: Output, report: inout Report) async throws {
        let dir = output.dir
        guard CommandLine.arguments.contains("--develop"), let name = FilmLabCheckArgs.value("--frame"), !name.isEmpty else {
            throw Failure("The requested Develop frame was not selected.")
        }
        let specified = CommandLine.arguments.contains("--filmlab-proof-fit")
        let choice = specified ? FilmLabCheckArgs.value("--filmlab-proof-fit") : EdgeOnlyFit.fill.rawValue
        guard let choice, let fit = EdgeOnlyFit(rawValue: choice) else { throw Failure("--filmlab-proof-fit accepts fill or whole.") }
        report.fit = fit.rawValue
        // A catalog photo (the library page's store) becomes a develop frame when it is opened: open it as the page
        // does, then wait for its frame. The store publishes its images a little after launch.
        let deadline = Date().addingTimeInterval(45)
        let store = MacLibraryUI.store(model)
        let photos = try await catalogPhotos([name], in: store, until: deadline)
        try output.validate(photos, in: store)
        let photo = photos[0]
        try await store.openInDevelop(photo.id)
        let openedBy = Date().addingTimeInterval(60)
        while store.images.first(where: { $0.id == photo.id })?.develop == nil && Date() < openedBy {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let id = store.images.first(where: { $0.id == photo.id })?.develop?.frameID,
              let frame = model.library.frame(id) else { throw Failure("The catalog photo did not open in Develop.") }
        report.frame = frame.fileName
        let session = try await Self.session(for: frame.id, in: model)
        guard frame.allowsEdgeOnly else {
            throw Failure(frame.rawEdgeSource ? "RAW original" : frame.isPair ? "Half-frame pair" :
                            frame.isDouble ? "Double exposure" : "Demo frame")
        }
        guard await FilmLabPersonalizeCheck.settle(session, frameID: frame.id, developedWith: model),
              var opened = session.frame else { throw Failure("The open frame did not settle.") }
        guard let source = opened.developSource, let input = CGImageSourceCreateWithURL(source as CFURL, nil)
        else { throw Failure("The original is unavailable for a Full export.") }
        let sourceProperties = properties(input)
        report.sourceProfile = sourceProperties[kCGImagePropertyProfileName] as? String
        if report.sourceProfile == nil {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            report.sourceProfile = CGImageSourceCreateImageAtIndex(input, 0, options)?.colorSpace?.name as String?
        }
        var recipe = ExportRecipe()
        recipe.format = .tiff; recipe.size = .full
        recipe.colour = report.sourceProfile?.lowercased().contains("p3") == true ? .displayP3 : .sRGB
        if let colour = FilmLabCheckArgs.value("--filmlab-proof-recipe-colour") {
            switch colour {
            case "srgb": recipe.colour = .sRGB
            case "p3": recipe.colour = .displayP3
            default: throw Failure("--filmlab-proof-recipe-colour accepts srgb or p3.")
            }
        }
        report.recipeColour = recipe.colour.rawValue
        opened.edit = session.edit
        report.format = opened.edit.filmEdge.format.rawValue
        report.finishedCropSuspended = !opened.edit.printCrop.isIdentity
        // A finished-canvas crop can cut the rectangle away. Keep the photo's own crop, and
        // compare both complete canvases. This catalog has no persistence or history writer.
        let original = opened.edit
        opened.edit.setAppliesFilm(false)
        opened.edit.resolveFilmOffEdge(eligible: true)
        opened.edit.printCrop = .default
        guard opened.edit.geometry.isIdentity, !opened.edit.editPassActs,
              model.darkroom.sceneAsk(opened, edit: opened.edit, longEdge: nil, cut: opened.edit.geometry) == nil else {
            throw Failure("Use a photo without digital edits or an ordinary crop for the original-pixel proof.")
        }
        opened.edit.filmEdge.edgeOnlyFit = fit
        opened.edit.filmEdge.active = false
        let seed = DemoLibrary.Seed(frames: [opened], selectedID: opened.id, linkedFolders: [],
                                    storage: model.library.storage, importBanner: nil, now: Date.init)
        let catalog = FrameCatalog(seed)
        defer { catalog.update(opened.id) { $0.edit = original } }
        let service = exporter(for: catalog, in: model)
        let work = dir.appendingPathComponent(".edge-proof-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: work) }
        let bareURL = dir.appendingPathComponent("bare.tif"), edgeURL = dir.appendingPathComponent("edge.tif")
        for url in [bareURL, edgeURL] where FileManager.default.fileExists(atPath: url.path) {
            throw Failure("Output already exists: " + url.lastPathComponent + ". Use a fresh proof directory.")
        }
        _ = try await export(opened, service, recipe, work, bareURL)
        report.bare = try info(bareURL)
        catalog.update(opened.id) { $0.edit.setFilmEdgeActive(true) }
        guard let edged = catalog.frame(opened.id), edged.usesEdgeOnly(edged.edit) else { throw Failure("Edge-only is unavailable.") }
        let plan = try await export(edged, service, recipe, work, edgeURL)
        report.edge = try info(edgeURL)
        guard let layout = plan.edgeOnly, let placement = EdgeOnlyComposite.export(plan, frame: edged) else { throw Failure("The export planner returned no edge-only placement.") }
        let box = Box(layout.rect)
        let region = Box(placement.exactSourceRect)
        report.plannedRect = box
        report.exactCanvasRect = box
        report.sourceCrop = Box(placement.sourceCrop)
        report.exactSourceRect = region
        guard report.bare?.bitDepth == 16, report.edge?.bitDepth == 16 else {
            throw Failure("Expected 16 bits per channel in both TIFF files.")
        }
        guard report.edge?.width == layout.shown.width, report.edge?.height == layout.shown.height else {
            throw Failure("The written canvas dimensions differ from the Full export plan.")
        }
        let counts = try await Task.detached(priority: .utility) {
            try compare(bareURL, edgeURL, at: box, region: region)
        }.value
        report.comparison = counts
        func matches(_ profile: String?) -> Bool {
            let p = profile?.lowercased() ?? ""
            return recipe.colour == .displayP3 ? p.contains("p3") : p.contains("srgb")
        }
        guard matches(report.bare?.profile) else { throw Failure("Unexpected TIFF colour profile.") }
        report.original = try await Task.detached(priority: .utility) { try againstOriginal(source, edgeURL, at: box, region: region, picture: layout.picture) }.value
        // Round 9: the edge-only file carries the ORIGINAL's pixels (`EdgeOnlyComposite.originalInEdge`), so the pass is
        // against the original; the film-off export (the engine's path, the recipe's space) is kept for information.
        guard report.original?.sourceProfileMatches == true else { throw Failure("The edge TIFF does not carry the source ICC profile.") }
        report.passed = report.original?.differingSamples == 0
        if !report.passed { report.reason = "The picture in the edge file differs from the original." }
    }

    @MainActor private static func export(_ frame: LibraryFrame, _ service: ExportService, _ recipe: ExportRecipe,
                                          _ work: URL, _ destination: URL) async throws -> ExportPlan {
        let made = service.prepared(frame, recipe)
        guard service.wroteFiles, !made.fromPreview, !made.plan.isCapped, !made.plan.unavailable,
              made.plan.decodeLongEdge == nil else { throw Failure("Full export unavailable for " + destination.lastPathComponent) }
        $staging.withValue(work) { service.start([frame.id], recipe: recipe) }
        guard let id = service.batch?.id else { throw Failure("Export did not start.") }
        defer {
            if service.batch?.id == id {
                if service.isExporting { service.stop() }
                service.clear()
            }
        }
        let deadline = Date().addingTimeInterval(600)
        while let batch = service.batch, batch.id == id, !batch.finished, Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let batch = service.batch, batch.id == id, let item = batch.items.first else { throw Failure("Lost the export batch.") }
        switch item.state {
        case .done:
            guard item.cappedFrom == nil, let file = item.file,
                  file.standardizedFileURL.path.hasPrefix(work.standardizedFileURL.path + "/")
            else { throw Failure("The Full export did not produce its staged TIFF.") }
            try FileManager.default.moveItem(at: file, to: destination)
        case .failed(let why), .notSaved(let why): throw Failure(why)
        case .stopped: throw Failure("Export stopped.")
        default: throw Failure("Export timed out.")
        }
        return made.plan
    }

    /// Compare the exported samples in the source's RGB space, independently of the recipe.
    private static func againstOriginal(_ sourceURL: URL, _ edgeURL: URL, at box: Box, region: Box, picture: PixelSize) throws -> Original {
        guard let src = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              let raw = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              let space = raw.colorSpace, space.model == .rgb,
              let edgeSrc = CGImageSourceCreateWithURL(edgeURL as CFURL, nil),
              let edgeSpace = CGImageSourceCreateImageAtIndex(edgeSrc, 0, nil)?.colorSpace else {
            throw Failure("Could not read the original and edge RGB profiles.")
        }
        var out = Original()
        let sourceICC = space.copyICCData() as Data?
        let orientation = properties(src)[kCGImagePropertyOrientation] as? Int ?? 1
        out.sourceBitDepth = properties(src)[kCGImagePropertyDepth] as? Int
        out.sourceType = CGImageSourceGetType(src) as String?
        out.exportProfile = properties(edgeSrc)[kCGImagePropertyProfileName] as? String
        out.sourceProfileMatches = out.exportProfile != nil && sourceICC != nil && sourceICC == (edgeSpace.copyICCData() as Data?)
        guard out.sourceProfileMatches else { return out }
        let w = raw.width, h = raw.height
        let swapped = (5...8).contains(orientation)
        guard picture.width == (swapped ? h : w), picture.height == (swapped ? w : h),
              region.x >= 0, region.y >= 0, region.x + region.width <= picture.width, region.y + region.height <= picture.height,
              box.width > 0, box.height > 0, box.width == region.width, box.height == region.height else {
            throw Failure("The oriented original differs in size from the planned picture.")
        }
        var pixels = [UInt16](repeating: 0, count: w * h * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let ctx = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 16, bytesPerRow: w * 8, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
            else { throw Failure("No 16-bit context in the source's profile.") }
            ctx.setBlendMode(.copy)
            ctx.interpolationQuality = .none
            ctx.draw(raw, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let edge = try RGB(edgeURL)
        defer { withExtendedLifetime(edge.data) {} }
        var sum = 0.0
        for y in 0..<h {
            for x in 0..<w {
                // Permute native samples by EXIF, independently of ImageIO's thumbnail orientation.
                let at: (Int, Int)
                switch orientation {
                case 2: at = (w - 1 - x, y)
                case 3: at = (w - 1 - x, h - 1 - y)
                case 4: at = (x, h - 1 - y)
                case 5: at = (y, x)
                case 6: at = (h - 1 - y, x)
                case 7: at = (h - 1 - y, w - 1 - x)
                case 8: at = (y, w - 1 - x)
                default: at = (x, y)
                }
                guard at.0 >= region.x, at.0 < region.x + region.width,
                      at.1 >= region.y, at.1 < region.y + region.height else { continue }
                out.comparedSamples += 3
                for c in 0..<3 {
                    let d = abs(Int(pixels[(y * w + x) * 4 + c]) - edge.value(box.x + at.0 - region.x, box.y + at.1 - region.y, c))
                    if d > 0 { out.differingSamples += 1; out.maxAbsDiff = max(out.maxAbsDiff, d) }
                    sum += Double(d)
                }
            }
        }
        guard out.comparedSamples == region.width * region.height * 3 else { throw Failure("Incomplete source comparison.") }
        out.meanAbsDiff = sum / Double(max(out.comparedSamples, 1))
        out.maxAbsDiff8bitUnits = Double(out.maxAbsDiff) / 257
        return out
    }

    private static func properties(_ source: CGImageSource) -> [CFString: Any] {
        CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    }

    private static func info(_ url: URL) throws -> FileInfo {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetType(src) as String? == UTType.tiff.identifier
        else { throw Failure("Unreadable TIFF: " + url.lastPathComponent) }
        let p = properties(src)
        guard let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int,
              let bits = p[kCGImagePropertyDepth] as? Int else { throw Failure("Missing TIFF dimensions or depth.") }
        return FileInfo(width: w, height: h, bitDepth: bits, fileBytes: try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0,
                        profile: p[kCGImagePropertyProfileName] as? String)
    }

    // Read provider bytes without a CGContext draw or a second colour transform. The first row is the top.
    private struct RGB {
        let width, height, stride, step, first: Int
        let little: Bool
        let data: CFData
        let bytes: UnsafePointer<UInt8>
        init(_ url: URL) throws {
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(src, 0, nil), image.bitsPerComponent == 16,
                  image.colorSpace?.model == .rgb, !image.bitmapInfo.contains(.floatComponents),
                  [48, 64].contains(image.bitsPerPixel), let data = image.dataProvider?.data,
                  let bytes = CFDataGetBytePtr(data) else { throw Failure("Expected 16-bit RGB in " + url.lastPathComponent) }
            width = image.width; height = image.height; stride = image.bytesPerRow; step = image.bitsPerPixel / 8
            let order = image.bitmapInfo.rawValue & CGBitmapInfo.byteOrderMask.rawValue
            guard [CGBitmapInfo.byteOrderDefault.rawValue, CGBitmapInfo.byteOrder16Little.rawValue,
                   CGBitmapInfo.byteOrder16Big.rawValue].contains(order),
                  stride >= width * step, CFDataGetLength(data) / stride >= height else { throw Failure("Unsupported TIFF row layout.") }
            little = order == CGBitmapInfo.byteOrder16Little.rawValue
            first = [.first, .premultipliedFirst, .noneSkipFirst].contains(image.alphaInfo) ? 2 : 0
            self.data = data; self.bytes = bytes
        }
        func value(_ x: Int, _ y: Int, _ c: Int) -> Int {
            let p = bytes + y * stride + x * step + first + c * 2
            return little ? Int(p[0]) | Int(p[1]) << 8 : Int(p[0]) << 8 | Int(p[1])
        }
    }

    private static func compare(_ a: URL, _ b: URL, at box: Box, region: Box) throws -> Counts {
        let bare = try RGB(a), edge = try RGB(b)
        defer { withExtendedLifetime((bare.data, edge.data)) {} }
        let dx = edge.width - region.width, dy = edge.height - region.height
        guard box.width == region.width, box.height == region.height, box.x >= 0, box.y >= 0,
              region.x >= 0, region.y >= 0, region.x + region.width <= bare.width, region.y + region.height <= bare.height,
              box.x <= dx, box.y <= dy else { throw Failure("Bare TIFF does not fit the planned rectangle.") }
        var counts = Counts()
        counts.comparedSamples = region.width * region.height * 3
        for y in 0..<region.height {
            let a = bare.bytes + (region.y + y) * bare.stride + region.x * bare.step, b = edge.bytes + (box.y + y) * edge.stride + box.x * edge.step
            if bare.step == edge.step, bare.first == edge.first, bare.little == edge.little,
               memcmp(a, b, region.width * bare.step) == 0 { continue }
            for x in 0..<region.width {
                for c in 0..<3 {
                    let delta = abs(bare.value(region.x + x, region.y + y, c) - edge.value(box.x + x, box.y + y, c))
                    if delta > 0 { counts.differingSamples += 1; counts.maxAbsDiff = max(counts.maxAbsDiff, delta) }
                }
            }
        }
        // Search all possible origins if cheap, otherwise just the registration neighbourhood.
        // Multiple matches are legitimate on a flat frame. Only the planned origin gets a full comparison.
        let all = (dx + 1) * (dy + 1) <= 250_000
        let xs = all ? 0...dx : max(0, box.x-4)...min(dx, box.x+4)
        let ys = all ? 0...dy : max(0, box.y-4)...min(dy, box.y+4)
        counts.searchWindow = Box(CGRect(x: xs.lowerBound, y: ys.lowerBound, width: xs.count, height: ys.count))
        let anchors = [(0, 0), (region.width-1, region.height-1), (region.width/2, region.height/2),
                       (region.width/3, 2*region.height/3), (3*region.width/4, region.height/4)]
        for y in ys {
            for x in xs where anchors.allSatisfy({ p in
                (0..<3).allSatisfy { bare.value(region.x + p.0, region.y + p.1, $0) == edge.value(x+p.0, y+p.1, $0) }
            }) {
                counts.anchorMatches += 1
                if x == box.x && y == box.y { counts.plannedOriginMatchedAnchors = true }
                if counts.firstSearchMatch == nil { counts.firstSearchMatch = Box(CGRect(x: x, y: y, width: region.width, height: region.height)) }
            }
        }
        return counts
    }
}
