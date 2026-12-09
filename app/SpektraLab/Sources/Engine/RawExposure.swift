// One RAW source recipe. Parameter readback and pixels use the same filter;
// EXIF exposure/ISO are provenance, never a second gain. Shared with the
// simulator qualification harness so the tested decode is the shipped one.
import CoreImage
import Foundation
import ImageIO

enum RawExposure {
    struct Prepared {
        var image: CIImage
        var asShot: (temperature: Double, tint: Double)
        var facts: RawExposureFacts
        /// The decode's own pixels before it is made smaller: what Core Image holds while it makes the picture,
        /// and what a scaled picture is rendered in bands of (`FrameDecoder.rawBandSourcePixels`).
        var sourcePixels: Double
        /// The black repair's pedestal as `how` names it (`RawBlack`): "" for every file it does not repair.
        var black = ""
        /// Diagnostic only: the helper's actual sampling mode, never part of the exposure recipe.
        var sampling = ""
        /// A LibRaw decode's camera calibration (`LibRawDecode`), which its neutral pick inverts; nil for Core Image's.
        var calibration: LibRawDecode.Calibration? = nil
        var how: String {
            "RAW \(facts.decoderVersion) \(sampling) [\(facts.treatment.rawValue); baseline=\(facts.baselineExposureEV); shadow=\(facts.appliedShadowBias)\(black)]"
        }
    }

    /// `lens`: the frame's lens correction as resolved; nil asks the resolver (`LensResolver.current`), as every decode does.
    /// It also says whether the file's black is repaired (`LensResolution.rawBlack`, `RawBlack`): a found file's pedestal
    /// is added to Core Image's linear output, before anything reads the pixels.
    ///
    /// An export keeps the decoder captured with its request, through a retry. Every open tries the selected decoder
    /// first and then the other, as 2.8.0 did — except a speculative export decode (`noFallback`, speed10): it is the
    /// selected decoder's or nothing, and the job then decodes in the foreground as it would have. A cancellation
    /// never starts the alternate decoder.
    static func prepare(_ url: URL, settings: DecodeSettings, longEdge: Int?, lens: LensResolution? = nil,
                        exportDecoder: RawDecoderChoice? = nil, noFallback: Bool = false) -> Prepared? {
        let choice = exportDecoder ?? RawDecoderChoice.current
        guard !LibRawDecode.isCancelled else { return nil }
        if choice == .libraw, let raw = LibRawDecode.prepare(url, settings: settings, longEdge: longEdge, lens: lens) {
            // Learn the System route now, off the main thread (Core Image's frame is already cached by the decode), so a
            // later switch to System stamps this file right without building a filter on the main thread.
            if !Thread.isMainThread, let stamp = LibRawDecode.FileStamp(url),
               routes.withLock({ $0.byPath[url.standardizedFileURL.path]?.stamp }) != stamp { learn(url) }
            return raw
        }
        guard !noFallback, !LibRawDecode.isCancelled else { return nil }
        if let apple = apple(url, settings: settings, longEdge: longEdge, lens: lens) {
            if choice == .system { record(url, apple: true) }
            return apple
        }
        guard !noFallback, choice == .system, !LibRawDecode.isCancelled else { return nil }
        let raw = LibRawDecode.prepare(url, settings: settings, longEdge: longEdge, lens: lens)
        if raw != nil { record(url, apple: false) }
        return raw
    }

    /// Whether Core Image can develop a file does not depend on its settings: one answer per file (path + stamp),
    /// and the last answer per file name for a frame whose original is away (its stamp must not lose the word).
    private struct Route {
        var stamp: LibRawDecode.FileStamp
        var apple: Bool
    }
    private static let routes = Locked<(byPath: [String: Route], byName: [String: Bool], learning: Set<String>)>(([:], [:], []))
    /// LibRaw's version, once read off the main thread (`LibRawDecode.version` starts the helper).
    private static let knownVersion = Locked<String?>(nil)

    /// What a decode of `url` with the System decoder chosen found: Core Image's picture, or LibRaw's in its place.
    static func record(_ url: URL, apple: Bool) {
        guard let stamp = LibRawDecode.FileStamp(url) else { return }
        if !apple, !Thread.isMainThread { knownVersion.withLock { $0 = LibRawDecode.version ?? "unknown" } }
        let path = url.standardizedFileURL.path, name = url.lastPathComponent.lowercased()
        routes.withLock {
            $0.byPath[path] = Route(stamp: stamp, apple: apple)
            $0.byName[name] = apple
        }
    }

    /// Ask Core Image once whether it can open `url` (its frame and baseline, no pixels), off the main thread.
    static func learn(_ url: URL) {
        guard !Thread.isMainThread else {
            let path = url.standardizedFileURL.path
            guard routes.withLock({ $0.learning.insert(path).inserted }) else { return }
            DispatchQueue.global(qos: .utility).async {
                learn(url)
                _ = routes.withLock { $0.learning.remove(path) }
            }
            return
        }
        let apple = LibRawDecode.appleFrame(url)?.baseline != nil
        record(url, apple: apple)
    }

    /// The stamp's word for a RAW developed with the System decoder chosen: "" where Core Image develops it, the LibRaw
    /// recipe where LibRaw stands in. Never builds a Core Image filter on the main thread: a file not yet known is
    /// taken as Core Image's until it is learned off-main (`learn`) or its first decode records the route (`prepare`).
    /// `fileName`: the frame's, for an original that is away (`url` nil, or no file there).
    static func fallbackWord(_ url: URL?, fileName: String? = nil, settings: DecodeSettings) -> String {
        guard RawDecoderChoice.current == .system, url != nil || fileName != nil else { return "" }
        let name = (url?.lastPathComponent ?? fileName ?? "").lowercased()
        var apple: Bool?
        if let url, let stamp = LibRawDecode.FileStamp(url) {
            let path = url.standardizedFileURL.path
            if let cached = routes.withLock({ $0.byPath[path] }), cached.stamp == stamp { apple = cached.apple }
            else if Thread.isMainThread { learn(url) }
            else { learn(url); apple = routes.withLock { $0.byPath[path]?.apple } }
        } else {
            apple = routes.withLock { $0.byName[name] }
        }
        guard apple == false else { return "" }
        let version: String
        if let known = knownVersion.withLock({ $0 }) { version = known }
        else if !Thread.isMainThread { version = LibRawDecode.version ?? "unknown"; knownVersion.withLock { $0 = version } }
        else { return "" }
        return "|system-fallback" + RawDecoderChoice.libraw.keyWord + "|libraw-version=" + version
            + "|treatment=" + settings.rawExposureTreatment.rawValue
    }

    private static func apple(_ url: URL, settings: DecodeSettings, longEdge: Int?, lens: LensResolution?,
                              checkingExtent: Bool = false) -> Prepared? {
        guard let filter = CIRAWFilter(imageURL: url) else { return nil }
        let asShot = (Double(filter.neutralTemperature), Double(filter.neutralTint))
        let baseline = filter.baselineExposure
        guard baseline.isFinite else { return nil }
        let exif = filter.properties[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        func number(_ key: CFString) -> Double? { (exif[key as String] as? NSNumber)?.doubleValue }
        var facts = RawExposureFacts(sourcePath: url.standardizedFileURL.path,
            treatment: settings.rawExposureTreatment, decoderVersion: filter.decoderVersion.rawValue,
            baselineExposureEV: Double(baseline), initialExposureEV: Double(filter.exposure),
            initialShadowBias: Double(filter.shadowBias), appliedExposureEV: Double(filter.exposure),
            appliedShadowBias: Double(filter.shadowBias), captureBiasEV: number(kCGImagePropertyExifExposureBiasValue),
            captureISO: (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.doubleValue,
            captureSeconds: number(kCGImagePropertyExifExposureTime), captureFNumber: number(kCGImagePropertyExifFNumber))
        recipe(filter, settings: settings)
        // The frame's lens correction as resolved (`LensResolver`): Core Image's where it really corrects (the flag set as
        // it always was, so those frames' pixels do not move); the app's step of the file's own or a database profile.
        let resolution = lens ?? LensResolver.current(url, decode: settings)
        LensCorrection.prepare(filter, url: url, decode: settings, coreImageAlways: true, resolution: resolution,
                               recordApplied: !checkingExtent)
        whiteBalance(filter, settings: settings)
        facts.appliedExposureEV = Double(filter.exposure)
        facts.appliedShadowBias = Double(filter.shadowBias)
        guard var image = filter.outputImage else { return nil }
        let whole = image.extent.integral
        guard !whole.isInfinite, !whole.isEmpty, whole.width.isFinite, whole.height.isFinite else { return nil }
        // A file whose deep shadows Core Image leaves below zero (`RawBlack`): its pedestal, and its shadows' colour faded to
        // neutral where the clamp destroyed it, in linear light, before the scale and everything after it. Nothing is done
        // to any other file, whose decode is what it was bit for bit.
        var how = ""
        if !checkingExtent, resolution.rawBlack {
            let pedestal = RawBlack.pedestal(url, settings: settings)
            if !pedestal.isZero {
                image = RawBlack.repair(pedestal, to: image)
                how = " black=" + pedestal.text + (RawBlack.fades ? ",neutral" : "")
            }
        }
        var prepared = Prepared(image: scaled(image, toLongEdge: longEdge), asShot: asShot, facts: facts,
                                sourcePixels: Double(whole.width) * Double(whole.height))
        prepared.black = how
        return prepared
    }

    /// The engine's recipe on `filter`, but the lens and the white balance: the file's own exposure reference kept,
    /// Apple's boosts, gamut mapping, local tone map and extended range off. Shared with `RawBlack`'s measurement.
    static func recipe(_ filter: CIRAWFilter, settings: DecodeSettings) {
        if settings.rawExposureTreatment.keepsSourceReference {
            // Preserve the per-file reference once, inside this decoder. In
            // particular do not add baseline, EXIF bias or ISO after decode.
            // `source-reference.2` adds its one stop here (`sourceOffsetEV`).
            filter.baselineExposure = filter.baselineExposure
            filter.exposure = Float(settings.rawExposureTreatment.sourceOffsetEV)
            filter.shadowBias = 0
        }
        filter.boostAmount = 0
        filter.boostShadowAmount = 0
        filter.isGamutMappingEnabled = false
        filter.localToneMapAmount = 0
        filter.extendedDynamicRangeAmount = 0
    }

    /// The frame's white balance on `filter`: as shot, a preset's kelvin, or the custom temperature and tint — each
    /// axis by its own mode since 2.4.1 (`DecodeSettings.tintAsShot`): an As Shot axis is the filter's own, the camera's.
    /// The temperature is set before the tint, as before: Core Image reads the pair at the output.
    static func whiteBalance(_ filter: CIRAWFilter, settings: DecodeSettings) {
        switch settings.whiteBalance {
        case .asShot: break
        case .custom: filter.neutralTemperature = Float(settings.temperature)
        default:
            if let kelvin = settings.whiteBalance.kelvin { filter.neutralTemperature = Float(kelvin) }
        }
        if settings.appliesTint { filter.neutralTint = Float(settings.tint) }
    }

    /// Same bounded, clamped Lanczos recipe as FrameDecoder; never use RAW
    /// scaleFactor (the RAW 9 extent fault is recorded in the October audit).
    static func scaled(_ image: CIImage, toLongEdge longEdge: Int?) -> CIImage {
        let whole = image.extent.integral
        let long = max(whole.width, whole.height)
        guard let longEdge, long > CGFloat(longEdge), let scale = CIFilter(name: "CILanczosScaleTransform") else { return image }
        let k = CGFloat(longEdge) / long
        scale.setValue(image.transformed(by: .init(translationX: -whole.origin.x, y: -whole.origin.y)).clampedToExtent(), forKey: kCIInputImageKey)
        scale.setValue(k, forKey: kCIInputScaleKey)
        scale.setValue(1.0, forKey: kCIInputAspectRatioKey)
        guard let out = scale.outputImage else { return image }
        return out.cropped(to: CGRect(x: 0, y: 0, width: (whole.width * k).rounded(), height: (whole.height * k).rounded()))
    }
}
