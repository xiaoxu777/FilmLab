//  LibRawDecode.swift — a RAW decoded by LibRaw, in its own process (Settings › Develop › RAW decoder, 2.4.2).
//
//  The helper is `Contents/Helpers/spkraw-host` (engine/raw-helper: its build, its protocol), the Windows/Linux line's
//  decoder on the same pinned LibRaw. It is run once per decode — never linked, never kept running — so a file that
//  crashes LibRaw costs one decode, and LibRaw's memory goes back with its process. It writes the frame as linear
//  ProPhoto RGBA float32, top row first, its orientation applied: what `RawExposure.prepare` hands on from Core Image,
//  so everything after the decode (the app's lens step, the scale, the bands, the proxy, the engine) is the same code.
//
//  What LibRaw's picture has that Apple's has not, and the reverse:
//  - its own camera matrices, demosaic (AHD) and highlight clip (`compatible16`: values in [0, 1]), so the colour is
//    another decoder's, by design;
//  - the same exposure: LibRaw applies no baseline exposure of its own, so the file's (as Core Image reads it) and the
//    treatment's offset (`sourceOffsetEV`, the +1 EV of `source-reference.2`) are applied as one gain — within 0.5 EV
//    of Core Image's on every file of RAW_decode_tests, most within 0.15 (`tools/libraw_decode_check.sh`);
//  - no Core Image lens correction: the app's own step (a database lens, a file's own parameters) still applies;
//  - no black repair (`RawBlack` repairs Core Image's clamp, which LibRaw does not have).
//
//  A file LibRaw cannot read, a helper that is missing or fails: the decode is Apple's, and the log says why
//  (`report`). The choice is deterministic for a file, so a picture kept under LibRaw's key is always the same one.

import CoreImage
import Darwin
import Foundation

enum LibRawDecode {
    /// Where the log is told of a decode that fell back (the app sets it to `Log.warn` at launch; a self-test has none).
    nonisolated(unsafe) static var report: (String, [String: String]) -> Void = { _, _ in }

    /// `Contents/Helpers/spkraw-host`, where the app's build phase puts it, unless `SPEKTRALAB_RAW_HOST` names another.
    static var executable: URL {
        if let path = ProcessInfo.processInfo.environment["SPEKTRALAB_RAW_HOST"], !path.isEmpty {
            return URL(fileURLWithPath: path)
        }
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/spkraw-host")
    }

    static var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: executable.path) }

    struct Header: Sendable {
        let size: PixelSize
        let orientation: Int
        let make: String?, model: String?, lens: String?
        let iso: Int?, shutter: Double?, aperture: Double?, focalLength: Double?

        init?(_ reply: [String: Any]) {
            guard reply["ok"] as? Bool == true, let w = reply["width"] as? Int, let h = reply["height"] as? Int,
                  w > 0, h > 0 else { return nil }
            let camera = reply["camera"] as? [String: Any]
            orientation = camera?["orientation"] as? Int ?? 1
            make = camera?["make"] as? String
            model = camera?["model"] as? String
            lens = (camera?["lens"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            iso = (camera?["iso"] as? NSNumber)?.intValue
            shutter = camera?["shutter_s"] as? Double
            aperture = camera?["aperture"] as? Double
            focalLength = camera?["focal_mm"] as? Double
            // spkraw-host's full-size --crop camera: the first inset, in sensor
            // coordinates, must fit wholly inside the unturned visible area.
            let turned = (5...8).contains(orientation)
            let sizes = reply["sizes"] as? [String: Any]
            if let visible = sizes?["visible"] as? [Int], visible == (turned ? [h,w] : [w,h]),
               let margin = sizes?["margins"] as? [Int], margin.count == 2,
               let c = (sizes?["inset_crops"] as? [[Int]])?.first, c.count == 4,
               c[0] != 65535, c[2] > 0, c[3] > 0, c[0] >= margin[0], c[1] >= margin[1],
               c[0] - margin[0] + c[2] <= visible[0], c[1] - margin[1] + c[3] <= visible[1] {
                size = PixelSize(width: turned ? c[3] : c[2], height: turned ? c[2] : c[3])
            } else {
                size = PixelSize(width: w, height: h)
            }
        }
    }

    struct FileStamp: Equatable {
        let device: dev_t, inode: ino_t, bytes: off_t
        let modifiedSeconds, modifiedNanos, changedSeconds, changedNanos: Int
        var word: String { "\(device):\(inode):\(bytes):\(modifiedSeconds):\(modifiedNanos):\(changedSeconds):\(changedNanos)" }
        init?(_ file: URL) {
            // Follow a linked original. One stat sees the identity and both nanosecond clocks together.
            var s = stat()
            guard stat(file.path, &s) == 0 else { return nil }
            device = s.st_dev; inode = s.st_ino; bytes = s.st_size
            modifiedSeconds = s.st_mtimespec.tv_sec; modifiedNanos = s.st_mtimespec.tv_nsec
            changedSeconds = s.st_ctimespec.tv_sec; changedNanos = s.st_ctimespec.tv_nsec
        }
    }

    static func hasTemporarySpace(for size: PixelSize) -> Bool {
        guard size.width > 0, size.height > 0,
              let free = try? FileManager.default.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
              free > 256 << 20 else { return false }
        // Keep 256 MiB free beside the actual helper output. Division also bounds malformed dimensions.
        return size.width <= (free - (256 << 20)) / 16 / size.height
    }

    private static let headers = Locked<[String: (stamp: FileStamp, header: Header?)]>([:])

    /// Only for missing Apple metadata. Cache a checked refusal as well as a
    /// readable header; a changed or reconnected original gets another probe.
    static func header(_ url: URL) -> Header? {
        let file = url.standardizedFileURL
        guard isAvailable, let stamp = FileStamp(file) else { return nil }
        if let old = headers.withLock({ $0[file.path] }), old.stamp == stamp { return old.header }
        guard let reply = try? run(["probe", file.path]) else { return nil }
        let header = Header(reply)
        if FileStamp(file) == stamp { headers.withLock { $0[file.path] = (stamp, header) } }
        return header
    }

    // MARK: giving way

    /// FilmLab: a decode run inside `body` gives way when `check` turns true: the helper is ended (it is its own process,
    /// so nothing of the app's is left half done) and the decode answers nil, without a fallback to Core Image's or to a
    /// full size. The check is the thread's own, so decodes on other threads are not touched; the engine's job asks it
    /// (`EngineHost.cancelled`).
    static func cancellable<T>(_ check: @escaping () -> Bool, _ body: () throws -> T) rethrows -> T {
        let thread = Thread.current.threadDictionary
        let before = thread[cancelKey]
        thread[cancelKey] = CancelCheck(check)
        defer { thread[cancelKey] = before }
        return try body()
    }

    /// Whether the decode under way on this thread has been asked to stop (`cancellable`). False outside one.
    static var isCancelled: Bool { (Thread.current.threadDictionary[cancelKey] as? CancelCheck)?.check() ?? false }

    private static let cancelKey = "spk.libraw.cancel"
    private final class CancelCheck: NSObject {
        let check: () -> Bool
        init(_ check: @escaping () -> Bool) { self.check = check }
    }

    /// The helper's LibRaw ("0.23.0-Snapshot202611"), asked once; nil when there is no helper that answers.
    static let version: String? = {
        guard isAvailable, let reply = try? run(["version"]), reply["ok"] as? Bool == true else { return nil }
        return reply["libraw"] as? String
    }()

    /// What a LibRaw decode learned that a neutral pick needs back (the helper's `calibration`), and the scale it was
    /// written at.
    struct Calibration: @unchecked Sendable {
        var json: [String: Any]
        var scale: Double
    }

    struct Decoded {
        var image: CIImage
        var asShot: (temperature: Double, tint: Double)
        var camera: [String: Any]
        var calibration: Calibration
        var version: String
        var width: Int
        var height: Int
        /// The file's baseline exposure applied (EV), as Core Image reads it.
        var baseline: Double
        var sampling = ""
    }

    /// Calibrated D50, gamma 1, ProPhoto's primaries: the helper's output, as `FrameDecoder` renders into.
    static let linearProPhoto: CGColorSpace = {
        let d50: [CGFloat] = [0.9642, 1.0, 0.8249], black: [CGFloat] = [0, 0, 0], gamma: [CGFloat] = [1, 1, 1]
        let m: [CGFloat] = [0.7976749, 0.2880402, 0.0, 0.1351917, 0.7118741, 0.0, 0.0313534, 0.0000857, 0.8252100]
        return CGColorSpace(calibratedRGBWhitePoint: d50, blackPoint: black, gamma: gamma, matrix: m)!
    }()

    /// The white balance the helper is asked for: nil for the camera's own on both axes. A preset or custom 色温 with
    /// an As Shot 色调 (or the reverse) needs the camera's number for the other axis, which a `probe` reads.
    static func whiteBalance(_ url: URL, settings: DecodeSettings) -> (temperature: Double, tint: Double)? {
        guard !settings.isAsShot else { return nil }
        let temperature = settings.temperatureAsShot ? nil : (settings.whiteBalance.kelvin.map { Double($0) } ?? settings.temperature)
        let tint = settings.appliesTint ? settings.tint : nil
        if let temperature, let tint { return (temperature, tint) }
        guard let probe = try? run(["probe", url.path]), let camera = probe["camera"] as? [String: Any],
              let shot = camera["as_shot"] as? [String: Any],
              let t = shot["temperature"] as? Double, let g = shot["tint"] as? Double else {
            return (temperature ?? 5500, tint ?? 0)
        }
        return (temperature ?? t, tint ?? g)
    }

    /// The whole frame, decoded by the helper. Nil, with the log told, when it cannot be.
    ///
    /// FilmLab: `half` asks LibRaw for half size (each 2×2 Bayer cell one pixel, no demosaic): measured on X1D II 50C
    /// 3FR files, interleaved, 0.29–0.40 s and 0.65 GB against 2.31–2.53 s and 2.27 GB at full size. The picture is
    /// then drawn back up to the frame's own size, so every size the app planned holds; only a preview that needs no
    /// more than half the frame on its long edge asks for it (`prepare`).
    static func decode(_ url: URL, settings: DecodeSettings, half: Bool = false) -> Decoded? {
        guard isAvailable else { report("LibRaw decoder missing", ["file": url.lastPathComponent]); return nil }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("spkraw-\(UUID().uuidString).f32")
        defer { unlink(out.path) }
        // The decoder's exposure, as Core Image's: the file's own baseline exposure (a DNG's BaselineExposure, the maker's
        // for other files, as Core Image reads it) and the treatment's offset (`RawExposure.recipe`). LibRaw applies no
        // baseline of its own; without it a frame sat 0.35 EV (most Nikons, Sonys) to 1.3 EV (the GFX 100RF, the Z6III)
        // under Core Image's, and the E-300 0.5 over (measured 2026-11-18, `tools/libraw_decode_check.sh`).
        let frame = appleFrame(url)
        if frame?.baseline == nil {
            report("Apple RAW baseline unavailable; using 0 EV", ["file": url.lastPathComponent])
        }
        let baseline = frame?.baseline ?? 0
        let scale = exp2(settings.rawExposureTreatment.sourceOffsetEV + baseline)
        var args = ["decode", url.path, out.path, "--rgba", "--scale", String(scale), "--crop", "camera"]
        if half { args.append("--half") }
        if let wb = whiteBalance(url, settings: settings) {
            args += ["--temperature", String(wb.temperature), "--tint", String(wb.tint)]
        }
        let reply: [String: Any]
        do { reply = try run(args) } catch Failure.cancelled {
            return nil
        } catch {
            report("LibRaw decode failed", ["file": url.lastPathComponent, "why": "\(error)"]); return nil
        }
        guard reply["ok"] as? Bool == true, let w = (reply["width"] as? Double).map(Int.init),
              let h = (reply["height"] as? Double).map(Int.init), w > 0, h > 0,
              (reply["channels"] as? Double) == 4 else {
            report("LibRaw decode refused", ["file": url.lastPathComponent,
                                            "why": (reply["message"] as? String) ?? "no reply"])
            return nil
        }
        // Mapped, not read: the file's pages are the picture's until Core Image has rendered it. Unlinked at once (the
        // `defer`); the mapping holds the pages until the last image made from it is gone.
        guard let data = try? Data(contentsOf: out, options: .alwaysMapped), data.count == w * h * 16 else {
            report("LibRaw decode short", ["file": url.lastPathComponent]); return nil
        }
        var image = CIImage(bitmapData: data, bytesPerRow: w * 16, size: CGSize(width: w, height: h),
                            format: .RGBAf, colorSpace: linearProPhoto)
        // A half-size decode, drawn at the full frame's scale (its pixels' centres, not its corners, line up again).
        let halved = reply["half"] as? Bool == true
        let fw = halved ? w * 2 : w, fh = halved ? h * 2 : h
        if halved {
            image = image.samplingLinear().transformed(by: CGAffineTransform(scaleX: 2, y: 2))
        }
        // The frame the library planned for: the helper cut the camera's own crop (`--crop camera`), which is Core
        // Image's frame to a pixel or two (measured 2026-11-18 over RAW_decode_tests: equal on 9 of 11 bodies, one row
        // or column short on the GFX 100RF and the E-300). Every size the app planned — an export's pixels, a crop's
        // fractions, the priced open (`ImportService.rawSize`, `ExportPlan`) — is Core Image's, so the last pixels are
        // made Core Image's: cut, or the edge row repeated. A frame further off than that is left as LibRaw made it.
        // FilmLab: Hasselblad 3FR/FFF (X1D II 50C: LibRaw 8278×6208, Core Image 8272×6200) is 6–8 px off, beyond the
        // 4 px allowed before, so a 3FR kept LibRaw's size and disagreed with every size the app planned. The cut is
        // now centred (the camera's margins are symmetric) and allowed up to 16 px on each axis.
        // Pentax KP (raw.pixls.us IMGP0237.PEF): LibRaw 6016×4024, Core Image 6016×4000, 24 rows off. Kept at LibRaw's
        // size it failed every film render ("decoded 1024x685 exceeds the priced open 1024x681"). The allowance is now
        // 16 px or 1.5% of the axis, whichever is larger, when LibRaw's frame is the larger one (a cut of its margins);
        // a smaller LibRaw frame is still padded by at most 16 repeated edge pixels.
        var size = (width: fw, height: fh)
        func near(_ apple: Int, _ libraw: Int) -> Bool {
            libraw >= apple ? libraw - apple <= max(16, Int(Double(libraw) * 0.015)) : apple - libraw <= 16
        }
        if let apple = frame.map({ (width: $0.width, height: $0.height) }), apple != size,
           near(apple.width, fw), near(apple.height, fh) {
            let dx = CGFloat(max(0, fw - apple.width) / 2), dy = CGFloat(max(0, fh - apple.height) / 2)
            image = image.clampedToExtent()
                .cropped(to: CGRect(x: dx, y: dy, width: CGFloat(apple.width), height: CGFloat(apple.height)))
                .transformed(by: CGAffineTransform(translationX: -dx, y: -dy))
            size = apple
        }
        let camera = reply["camera"] as? [String: Any] ?? [:]
        let shot = camera["as_shot"] as? [String: Any]
        let asShot = ((shot?["temperature"] as? Double) ?? 5500, (shot?["tint"] as? Double) ?? 0)
        let calibration = Calibration(json: reply["calibration"] as? [String: Any] ?? [:], scale: scale)
        return Decoded(image: image, asShot: asShot, camera: camera, calibration: calibration,
                       version: "libraw " + ((reply["libraw"] as? String) ?? "?"), width: size.width, height: size.height,
                       baseline: baseline, sampling: "[\(halved ? "half" : "full") \(w)x\(h)]")
    }

    private static let thumbnailGate = NSLock()

    /// Last resort for an undecodable Apple tile. Serialize half-size helper buffers across both grids.
    static func halfThumbnail(_ url: URL, edge: Int) -> CGImage? {
        guard !Thread.isMainThread, edge > 0 else { return nil }
        thumbnailGate.lock()
        defer { thumbnailGate.unlock() }
        guard let raw = decode(url, settings: DecodeSettings(), half: true),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let image = RawExposure.scaled(raw.image, toLongEdge: edge)
        let context: CIContext? = CIContext(options: [.cacheIntermediates: false])
        return context?.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: space)
    }

    /// Core Image's frame of `url` (its output's extent: no pixels are decoded) and its baseline exposure, kept by path;
    /// nil where Core Image cannot open it.
    static func appleFrame(_ url: URL) -> (width: Int, height: Int, baseline: Double?)? {
        let key = url.standardizedFileURL.path
        let stamp = FileStamp(url)
        if let stamp, let kept = appleFrames.withLock({ $0[key] }), kept.stamp == stamp { return kept.frame }
        guard let filter = CIRAWFilter(imageURL: url), let extent = filter.outputImage?.extent.integral, !extent.isInfinite, extent.width >= 1, extent.height >= 1
        else { return nil }
        let baseline = Double(filter.baselineExposure)
        let frame = (width: Int(extent.width), height: Int(extent.height), baseline: baseline.isFinite ? baseline : nil)
        if let stamp { appleFrames.withLock { $0[key] = (stamp, frame) } }
        return frame
    }
    static func appleSize(_ url: URL) -> (width: Int, height: Int)? { appleFrame(url).map { ($0.width, $0.height) } }
    private static let appleFrames = Locked<[String: (stamp: FileStamp, frame: (width: Int, height: Int, baseline: Double?))]>([:])

    /// `RawExposure.prepare`'s answer from LibRaw's pixels: the same `Prepared`, the app's lens step on it where the frame
    /// has one (`LensResolution`), scaled to `longEdge` the same way.
    static func prepare(_ url: URL, settings: DecodeSettings, longEdge: Int?, lens: LensResolution?) -> RawExposure.Prepared? {
        // Half size where the preview asks for no more than half the frame's long edge (Core Image's frame, read
        // without decoding a pixel). An export, a 1:1 view or a long edge unknown is a full decode, as before.
        let half: Bool = {
            // A file Core Image cannot open (a GFX RAF, an IIQ) is measured by the helper's own probe.
            guard let longEdge, longEdge > 0,
                  let frame = appleSize(url) ?? header(url).map({ ($0.size.width, $0.size.height) }) else { return false }
            return longEdge * 2 <= max(frame.0, frame.1)
        }()
        guard let decoded = decode(url, settings: settings, half: half) ?? (half && !isCancelled ? decode(url, settings: settings) : nil)
        else { return nil }
        var image = decoded.image
        let resolution = lens ?? LensResolver.current(url, decode: settings)
        LensCorrection.applied.withLock { $0[url.standardizedFileURL.path] = resolution.word }
        if resolution.on, let profile = resolution.base.profile ?? LensCorrection.profile(url),
           let step = LensResolution.step(profile, resolution.amounts) {
            let filter = LensProfileFilter()
            filter.profile = step
            filter.distortionAmount = resolution.amounts.distortion
            filter.vignettingAmount = resolution.amounts.vignetting
            filter.chromaticAberration = resolution.amounts.chromaticAberration
            filter.hideDistortedAreas = resolution.amounts.hideDistortedAreas
            filter.inputImage = image
            image = filter.outputImage ?? image
        }
        let offset = settings.rawExposureTreatment.sourceOffsetEV
        let facts = RawExposureFacts(sourcePath: url.standardizedFileURL.path, treatment: settings.rawExposureTreatment,
            decoderVersion: decoded.version, baselineExposureEV: decoded.baseline, initialExposureEV: offset, initialShadowBias: 0,
            appliedExposureEV: offset, appliedShadowBias: 0, captureBiasEV: nil,
            captureISO: (decoded.camera["iso"] as? Double).flatMap { $0 > 0 ? $0 : nil },
            captureSeconds: (decoded.camera["shutter_s"] as? Double).flatMap { $0 > 0 ? $0 : nil },
            captureFNumber: (decoded.camera["aperture"] as? Double).flatMap { $0 > 0 ? $0 : nil })
        var prepared = RawExposure.Prepared(image: RawExposure.scaled(image, toLongEdge: longEdge), asShot: decoded.asShot,
                                            facts: facts, sourcePixels: Double(decoded.width * decoded.height))
        prepared.calibration = decoded.calibration
        prepared.sampling = decoded.sampling
        return prepared
    }

    /// The white balance that makes linear ProPhoto `rgb` (as the decode under `calibration` rendered it) grey: LibRaw's
    /// own camera calibration inverted in closed form (`spkhost::neutral_temperature_tint`, the Windows line's pick).
    static func neutral(_ rgb: SIMD3<Double>, calibration: Calibration) -> (temperature: Double, tint: Double)? {
        let s = calibration.scale
        let body: [String: Any] = ["calibration": calibration.json, "rgb": [rgb.x / s, rgb.y / s, rgb.z / s]]
        guard let input = try? JSONSerialization.data(withJSONObject: body),
              let reply = try? run(["neutral"], stdin: input), reply["ok"] as? Bool == true,
              let t = reply["temperature"] as? Double, let g = reply["tint"] as? Double else { return nil }
        return (t, g)
    }

    // MARK: the process

    enum Failure: Error, CustomStringConvertible {
        case spawn(Int32), signalled(Int32), unreadable(String), cancelled
        var description: String {
            switch self {
            case .cancelled: "the decode gave way to another job"
            case .spawn(let rc): "could not start the helper (\(rc))"
            case .signalled(let s): "the helper stopped on signal \(s)"
            case .unreadable(let text): "unreadable reply: \(text.prefix(200))"
            }
        }
    }

    /// Runs the helper with `arguments` to its end and returns its one JSON line. An error reply (exit 2) is returned as
    /// it is (`ok` false); a crash or no JSON throws.
    static func run(_ arguments: [String], stdin: Data? = nil) throws -> [String: Any] {
        var inPipe: [Int32] = [-1, -1], outPipe: [Int32] = [-1, -1]
        guard pipe(&outPipe) == 0 else { throw Failure.spawn(errno) }
        if stdin != nil, pipe(&inPipe) != 0 { close(outPipe[0]); close(outPipe[1]); throw Failure.spawn(errno) }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        if stdin != nil { posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0) }
        else { posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0) }
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Only the descriptors above reach the helper (`HelperProcess` says why).
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        let argv = [executable.path] + arguments
        var cargs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        var child: pid_t = 0
        let rc = posix_spawn(&child, executable.path, &actions, &attributes, &cargs, environ)
        close(outPipe[1])
        if stdin != nil { close(inPipe[0]) }
        guard rc == 0 else {
            close(outPipe[0]); if stdin != nil { close(inPipe[1]) }
            throw Failure.spawn(rc)
        }
        if let stdin {
            // A few hundred bytes: under a pipe's buffer, so writing before reading cannot deadlock.
            _ = stdin.withUnsafeBytes { write(inPipe[1], $0.baseAddress, $0.count) }
            close(inPipe[1])
        }
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        // The reply comes at the end of the decode; until then the pipe is watched every 20 ms for the job's cancel
        // (`cancellable`), and a cancelled decode's helper is ended where it is.
        var gaveWay = false
        var watched = pollfd(fd: outPipe[0], events: Int16(POLLIN), revents: 0)
        while true {
            let ready = poll(&watched, 1, 20)
            if ready == 0 {
                if isCancelled { gaveWay = true; kill(child, SIGKILL); break }
                continue
            }
            if ready < 0 { if errno == EINTR { continue } else { break } }
            let n = read(outPipe[0], &buffer, buffer.count)
            if n > 0 { output.append(buffer, count: n) } else if n < 0, errno == EINTR { continue } else { break }
        }
        close(outPipe[0])
        var status: Int32 = 0
        while waitpid(child, &status, 0) == -1, errno == EINTR {}
        if gaveWay { throw Failure.cancelled }
        let signal = status & 0x7f
        if signal != 0 { throw Failure.signalled(signal) }
        guard let object = try? JSONSerialization.jsonObject(with: output) as? [String: Any] else {
            throw Failure.unreadable(String(decoding: output, as: UTF8.self))
        }
        return object
    }
}
