// Release check copy: measure the Develop canvas and its full-weight HDR renditions in SDR-white units.
#if targetEnvironment(macCatalyst)
import Darwin
import Foundation
import UIKit

enum HDRProbe {
    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private struct Stats: Encodable {
        let maxY, p999, p99, p95, p50, fractionOver1, fractionOver2: Double
        let midtonePixels: Int
        let midtoneMeanEV, midtoneMaxEV: Double?
    }

    private struct Row: Encodable {
        let mode: String
        var stats: Stats?
        var headroom, kneeLog2Y, kneeEV, yWhite: Double?
        var error: String?
    }

    private struct Picture: Encodable {
        let file: String
        var film: String?
        var paper: String?
        var size: PixelSize?
        /// How a new photograph opens before the probe sets anything (round 9: the owner, "默认关，我手动开").
        var opensWith: String?
        var sdrP999: Double?
        var rows: [Row] = []
        var error: String?
    }

    @MainActor private static var started = false
    @MainActor static func startIfAsked(_ model: AppServices) {
        guard FilmLabCheckCopy.isOne && CommandLine.arguments.contains("--hdr-probe"), !started else { return }
        started = true
        Task {
            do {
                try await run(model)
                exit(0)
            } catch {
                Log.note(.develop, "HDR probe failed", ["error": error.localizedDescription])
                FileHandle.standardError.write(Data(("HDR probe: " + error.localizedDescription + "\n").utf8))
                exit(1)
            }
        }
    }

    @MainActor private static func run(_ model: AppServices) async throws {
        let args = CommandLine.arguments
        func argument(_ flag: String) throws -> String {
            guard let value = FilmLabCheckArgs.value(flag), !value.hasPrefix("--"), !value.isEmpty else {
                throw Failure("Missing value for " + flag)
            }
            return value
        }
        let out = URL(fileURLWithPath: try argument("--hdr-probe"), isDirectory: true)
        let film = args.contains("--hdr-probe-film") ? try argument("--hdr-probe-film") : nil
        if let film, StockCatalog.shared.stock(film)?.isFilm != true { throw Failure("Unknown film: " + film) }
        let edgeText = args.contains("--hdr-probe-long-edge") ? try argument("--hdr-probe-long-edge") : "2048"
        guard let edge = Int(edgeText), edge > 0 else { throw Failure("Invalid long edge: " + edgeText) }
        guard let i = args.firstIndex(of: "--hdr-probe-pictures") else { throw Failure("Missing --hdr-probe-pictures") }
        let paths = args.dropFirst(i + 1).prefix { !$0.hasPrefix("--") }
        guard !paths.isEmpty else { throw Failure("No input pictures") }
        guard model.darkroom.makesPictures else { throw Failure(model.darkroom.failure ?? "Engine unavailable") }
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        // Created exclusively, once, at the end (review 2 #7): never replaces a file already in the folder.
        for name in ["hdr-probe.json", "hdr-probe.txt"] where FileManager.default.fileExists(atPath: out.appending(path: name).path) {
            throw Failure("Refusing to overwrite " + out.appending(path: name).path)
        }
        var pictures: [Picture] = []
        for path in paths {
            var picture = Picture(file: path)
            do {
                try await measure(URL(fileURLWithPath: path), model: model, film: film, edge: edge, picture: &picture)
            } catch { picture.error = error.localizedDescription }
            pictures.append(picture)
        }
        try write(pictures, to: out)
        guard !pictures.contains(where: { $0.error != nil || $0.rows.contains { $0.error != nil } }) else {
            throw Failure("Some measurements failed; see " + out.appending(path: "hdr-probe.txt").path)
        }
        Log.note(.develop, "HDR probe finished", ["pictures": pictures.count, "output": out.path])
    }

    @MainActor private static func measure(_ url: URL, model: AppServices, film: String?, edge: Int,
                                           picture: inout Picture) async throws {
        guard let info = ImportService.probe(url) else { throw Failure("Cannot read " + url.path) }
        // The importer's new-frame recipe, without adopting a catalog row or writing an edit.
        var frame = ImportService(model: model).proxyFrame(info)
        picture.opensWith = "hdr=\(frame.edit.hdr) hdrChoice=\(frame.edit.hdrChoice.map(String.init) ?? "nil")"
            + " printEDR=\(frame.edit.params.extendedDynamicRange) settings.hdrByDefault=\(model.settings.hdrByDefault)"
            + " settings.edrByDefault=\(model.settings.edrByDefault)"
        frame.previewSize = info.size.scaled(toLongEdge: edge)
        if let film { frame.edit.params.load(film: film, recommendingPaper: false) }
        frame.edit.hdr = false
        frame.edit.params.extendedDynamicRange = false
        frame.edit.params.edrAmount = 1
        picture.film = frame.edit.params.filmStock
        picture.paper = frame.edit.params.printStock
        _ = await model.darkroom.resolveLens(frame)
        defer { model.darkroom.closeEditing(frame.id) }

        let sdr = try await canvas(frame, model: model)
        picture.size = PixelSize(width: sdr.width, height: sdr.height)
        // Bitmap work off the main actor (review 2 #13), as the HDR rows below.
        let (base, control) = try await Task.detached(priority: .userInitiated) {
            let base = try luminance(sdr, linearHalf: false)
            return (base, try statistics(base, relativeTo: base))
        }.value
        picture.sdrP999 = control.p999
        picture.rows.append(Row(mode: "SDR-off", stats: control))

        // Capture the four answers while the open session still holds the EDR-off print.
        var hdr: [Row] = []
        for h in [2.0, 4, 8, 16] {
            var row = Row(mode: "HDR-\(Int(h))", headroom: h)
            Log.note(.develop, "HDR probe curve", ["file": frame.fileName, "H": h])
            do {
                guard let answer = await model.darkroom.hdrCurve(frame.id, headroom: h) else { throw Failure("No open HDR session") }
                switch answer {
                case .refused(let why): throw Failure(why)
                case .curve(let c):
                    row.kneeLog2Y = c.kneeLog2Y
                    row.kneeEV = c.kneeEV
                    row.yWhite = c.yWhite
                    row.stats = try await Task.detached(priority: .userInitiated) {
                        let image = try HDRRendition.make(sdr, look: HDRLook(c), weight: 1, display: false)
                        return try statistics(luminance(image, linearHalf: true), relativeTo: base)
                    }.value
                }
            } catch let error as Failure { row.error = error.localizedDescription }
            catch { row.error = String(describing: error) }
            hdr.append(row)
        }

        frame.edit.params.extendedDynamicRange = true
        var edr = Row(mode: "SDR-EDR-on")
        do {
            let image = try await canvas(frame, model: model)
            guard image.width == sdr.width, image.height == sdr.height else { throw Failure("EDR changed the canvas dimensions") }
            edr.stats = try await Task.detached(priority: .userInitiated) {
                try statistics(luminance(image, linearHalf: false), relativeTo: base)
            }.value
        } catch { edr.error = error.localizedDescription }
        picture.rows.append(edr)
        picture.rows += hdr
    }

    @MainActor private static func canvas(_ frame: LibraryFrame, model: AppServices) async throws -> CGImage {
        let router = model.darkroom, edit = frame.edit
        Log.note(.develop, "HDR probe develop", ["file": frame.fileName, "EDR": edit.params.extendedDynamicRange])
        let edge = frame.previewDevelopLongEdge(edit)
        let job = RenderJob(frameID: frame.id, kind: .canvasDevelop, tier: .live, canvas: frame.canvas(edit),
                            decodesOriginal: true, original: router.openSize(frame, edit: edit),
                            opens: frame.previewDevelopOpens(edit), rawDecode: router.decodesRAW(frame, edit: edit))
        let previous = router.onCanvas
        var landed: CGImage?
        router.onCanvas = { id, image, stamp in
            if id == frame.id { landed = image.cgImage }
            else { previous?(id, image, stamp) }
        }
        defer { router.onCanvas = previous }
        guard router.prepare(job, frame: frame, edit: edit, purpose: .canvas, longEdge: edge) else {
            throw Failure("Could not prepare canvas")
        }
        let id = model.scheduler.submit(job)
        switch await model.scheduler.outcome(of: id) {
        case .cancelled: throw Failure("Canvas cancelled")
        case .failed(let why): throw Failure(why)
        case .finished: break
        }
        // Delivery is posted to the main actor independently of the scheduler's completion.
        let deadline = ContinuousClock.now + .seconds(10)
        while landed == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        guard let landed else { throw Failure("No delivered canvas for " + frame.fileName) }
        return landed
    }

    private static let decoded = (0...65535).map { HDRMath.decode(Double($0) / 65535) }
    private static let half = (0...65535).map { Double(HDRMath.half(UInt16($0))) }

    private static func luminance(_ image: CGImage, linearHalf: Bool) throws -> [Double] {
        let w = image.width, h = image.height
        func read(_ bytes: UnsafeRawPointer, stride: Int, table: [Double]) -> [Double] {
            let p = bytes.assumingMemoryBound(to: UInt16.self)
            return (0..<(w * h)).map { i in
                let j = (i / w) * stride + (i % w) * 4
                return HDRMath.luminance(table[Int(p[j])], table[Int(p[j + 1])], table[Int(p[j + 2])])
            }
        }
        if linearHalf {
            guard image.bitsPerPixel == 64, image.bitsPerComponent == 16, image.bitmapInfo.contains(.floatComponents),
                  let data = image.dataProvider?.data, CFDataGetLength(data) >= image.bytesPerRow * h,
                  let bytes = CFDataGetBytePtr(data) else { throw Failure("Expected a linear half-float rendition") }
            return withExtendedLifetime(data) { read(bytes, stride: image.bytesPerRow / 2, table: half) }
        }
        // Match hg_rows' 16-bit Display P3 input and transfer exactly, including its row order.
        let format = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 16, bytesPerRow: w * 8,
                                  space: space, bitmapInfo: format), let bytes = ctx.data else { throw Failure("No SDR bitmap") }
        ctx.setBlendMode(.copy)
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return withExtendedLifetime(ctx) { read(bytes, stride: w * 4, table: decoded) }
    }

    private static func statistics(_ y: [Double], relativeTo base: [Double]) throws -> Stats {
        guard !y.isEmpty, y.count == base.count else { throw Failure("Luminance planes differ in size") }
        var over1 = 0, over2 = 0, mid = 0, sum = 0.0, peak = -Double.infinity
        for i in y.indices {
            let v = y[i]
            guard v.isFinite, v >= 0 else { throw Failure("Invalid luminance at pixel \(i)") }
            if v > 1 { over1 += 1 }
            if v > 2 { over2 += 1 }
            if (0.05...0.40).contains(base[i]) {
                let ev = log2(v / base[i])
                mid += 1
                sum += ev
                peak = max(peak, ev)
            }
        }
        let sorted = y.sorted(), n = Double(y.count)
        func percentile(_ p: Double) -> Double { sorted[Int(ceil(n * p)) - 1] }
        return Stats(maxY: sorted[sorted.count - 1], p999: percentile(0.999), p99: percentile(0.99),
                     p95: percentile(0.95), p50: percentile(0.5), fractionOver1: Double(over1) / n,
                     fractionOver2: Double(over2) / n, midtonePixels: mid,
                     midtoneMeanEV: mid > 0 ? sum / Double(mid) : nil, midtoneMaxEV: mid > 0 ? peak : nil)
    }

    /// Through `FilmLabCheckOutput.create` (perf9's): check copy only, a scratch parent, created exclusively.
    @MainActor private static func save(_ data: Data, _ url: URL) throws {
        guard let handle = FilmLabCheckOutput.create(url.path, extensions: ["json", "txt"]) else {
            throw Failure("Refusing to write " + url.path)
        }
        try handle.write(contentsOf: data)
        try handle.close()
    }

    @MainActor private static func write(_ pictures: [Picture], to out: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "+inf", negativeInfinity: "-inf", nan: "nan")
        try save(encoder.encode(pictures), out.appending(path: "hdr-probe.json"))
        func fmt(_ v: Double?) -> String { v.map { String(format: "%.6g", $0) } ?? "—" }
        var lines = ["Linear Display P3 Y (SDR white = 1). Midtone EV relative to SDR-off at Y = 0.05–0.40."]
        for p in pictures {
            lines += ["", "\(p.file)   \(p.film ?? "?") / \(p.paper ?? "?")   SDR-off p99.9 = \(fmt(p.sdrP999))",
                      "opens with: " + (p.opensWith ?? "?"),
                      "mode\tmax\tp99.9\tp99\tp95\tp50\tfrac>1\tfrac>2\tmidMeanEV\tmidMaxEV\tkneeLog2Y\tkneeEV\tyWhite"]
            for row in p.rows {
                if let s = row.stats {
                    let values = [s.maxY, s.p999, s.p99, s.p95, s.p50, s.fractionOver1, s.fractionOver2,
                                  s.midtoneMeanEV, s.midtoneMaxEV, row.kneeLog2Y, row.kneeEV, row.yWhite]
                    lines.append(([row.mode] + values.map(fmt)).joined(separator: "\t"))
                } else { lines.append("\(row.mode)\tERROR \(row.error ?? "Missing measurement")") }
            }
            if let reason = p.error { lines.append("ERROR " + reason) }
        }
        try save(Data((lines.joined(separator: "\n") + "\n").utf8), out.appending(path: "hdr-probe.txt"))
    }
}
#endif
