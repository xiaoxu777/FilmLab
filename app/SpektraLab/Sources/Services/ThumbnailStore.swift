//  ThumbnailStore.swift — pictures for the page, at the size the page shows them.
//
//  The frontend's share of RAM-first (RFC-036 §6.3's `r_app`). A library tile
//  is 130 pt; decoding the picture behind it at full size to draw 390 pixels of
//  it would cost a hundred times the memory the tile needs, on every tile. So:
//
//  - **ImageIO makes the thumbnail at the asked size**, straight from the file
//    (`kCGImageSourceThumbnailMaxPixelSize`): the full bitmap is never held.
//  - **Decoding is off the main thread**, inside its own autorelease pool, so a
//    scroll does not pile up autoreleased buffers (the bench leaked 72 → 646 MB
//    over four photos that way: the handoff, §7).
//  - **The cache is bounded by bytes**, not by count, and is emptied on a
//    memory warning — before the engine is asked to give anything back.
//
//  The scheduler owns renders; this owns only what is already a picture on
//  disk (a preview copy, a bundled demo frame).

import ImageIO
import SwiftUI
import UIKit

/// A RAW's embedded preview is its camera's own JPEG, made in the camera's picture style: a camera set
/// to a black-and-white style embeds a grey preview of a colour RAW (the owner's Leica Q3, 2026-11-05:
/// the crop page's "before the film" picture was black and white; `L1026319.DNG`'s embedded preview
/// measured 0.0 mean chroma of 255, its RAW decoded 54.5). The preview stands for the photo only where
/// it keeps the photo's colour: a grey preview of a colour RAW is the camera's look, and the RAW is
/// decoded for an imported preview copy by Core Image's RAW filter (`ImportService.rawDecoded`), off the main thread,
/// once per size. Not by ImageIO's `kCGImageSourceCreateThumbnailFromImageAlways`: asked for 3,000 px
/// or more of that Q3 DNG it returns the camera's full-size embedded JPEG, grey (measured: 1,600 px
/// decoded, chroma 54.4; 3,000, 5,000 and 9,520 px chroma 0.0). A monochrome sensor's RAW (a Leica Monochrom, whose model says so, or a DNG ImageIO
/// does not call RGB) keeps its grey preview. A toned black-and-white style is not caught.
enum RawPreviewColour {
    /// Library and Light Table workers share the same repair. Keep generated grid images small even
    /// when a zoomed view asks for a large texture. Synchronous snapshot reads never demosaic on main.
    static func tile(_ url: URL, source: CGImageSource?, longEdge: Int) -> RawEmbeddedPreview.Thumbnail? {
        let isRAW = RawFormats.recognizes(url, imageType: source.flatMap { CGImageSourceGetType($0) as String? })
        let embedded = RawEmbeddedPreview.thumbnail(url, source: source, longEdge: longEdge, isRAW: isRAW)
        guard isRAW else { return embedded }
        let grey = embedded.flatMap { e in source.map { lost(e.image, in: $0) } } == true
        // A preview under half the tile asked (at most 512 px) is made again from the RAW where it can be: an Indigo
        // DNG's 252 × 189 was blurred up in the grid and the Light Table. The small one stays if nothing better comes.
        let small = embedded.map { max($0.image.width, $0.image.height) < min(longEdge, 512) / 2 } == true
        if let embedded, !grey, !small { return embedded }
        guard !Thread.isMainThread, longEdge > 0 else { return grey ? nil : embedded }

        let edge = min(longEdge, 1600)
        var candidate = embedded
        if candidate == nil || small, let source {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: edge]
            if let made = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
               RawEmbeddedPreview.fits(made, RawEmbeddedPreview.frameAspect(url, source: source)) {
                if !lost(made, in: source) { return (made, "ImageIO generated thumbnail") }
                if candidate == nil { candidate = (made, "ImageIO generated thumbnail") }
            }
        }
        if let image = ImportService.rawDecoded(url, longEdge: edge) { return (image, "CIRAWFilter thumbnail") }
        // No Apple reader or it could not repair the colour. A grid never retries this at full size.
        if let image = LibRawDecode.halfThumbnail(url, edge: edge) { return (image, "LibRaw half thumbnail") }
        return candidate
    }

    /// Whether `preview` is grey while the RAW in `source` holds colour.
    static func lost(_ preview: CGImage, in source: CGImageSource) -> Bool {
        isGrey(preview) && holdsColour(source)
    }

    static func holdsColour(_ source: CGImageSource) -> Bool {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              (props[kCGImagePropertyColorModel] as? String) == (kCGImagePropertyColorModelRGB as String) else { return false }
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let camera = (tiff?[kCGImagePropertyTIFFModel] as? String ?? "").lowercased()
        return !camera.contains("monochrom")
    }

    /// The picture drawn at 32 px: its mean of max − min channel, of 255, under 1 (a JPEG of a grey
    /// picture measures 0.0; a colour photograph tens).
    static func isGrey(_ image: CGImage) -> Bool {
        let w = 32, h = max(1, 32 * image.height / max(image.width, 1))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drew: Bool = px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drew else { return false }
        var sum = 0
        for i in stride(from: 0, to: px.count, by: 4) {
            let r = px[i], g = px[i + 1], b = px[i + 2]
            sum += Int(max(r, g, b)) - Int(min(r, g, b))
        }
        return Double(sum) / Double(w * h) < 1
    }
}

final class ThumbnailStore: @unchecked Sendable {
    static let shared = ThumbnailStore()

    private final class Pixels {
        let image: UIImage
        let stamp: String?
        let source: String?
        init(_ image: UIImage, stamp: String? = nil, source: String? = nil) {
            self.image = image; self.stamp = stamp; self.source = source
        }
    }
    private let cache = NSCache<NSString, Pixels>()
    /// Bound the decodes (perf5, item 37): an unbounded concurrent queue started a thread per visible tile
    /// of a 2,053-photo folder — dozens of HEIC/RAW-preview decodes at once, ~300% CPU, beside the scroll.
    private let workers: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.spektralab.thumbnails"
        q.maxConcurrentOperationCount = DevicePolicy.current.limits.thumbnailDecodes
        q.qualityOfService = .userInitiated
        return q
    }()
    /// Requests waiting for a decode already queued or running, by cache key, with how many callers still want it.
    private var waiting: [NSString: (wanted: Int, continuations: [CheckedContinuation<UIImage?, Never>])] = [:]
    /// The sizes each picture has been made at, so one of them can stand in
    /// while another is decoded (`cachedAny`). The cache may have dropped any
    /// of them; this only says where to look.
    private let lock = NSLock()
    private var sizes: [String: Set<Int>] = [:]
    private var opening: (frame: UUID, picture: PictureRef, image: UIImage)?

    /// The regular 64 MiB budget holds about 110 tiles at 3×, or four canvases.
    init(byteLimit: Int = DevicePolicy.current.limits.thumbnailCacheBytes) {
        cache.totalCostLimit = byteLimit
    }

    static func url(for picture: PictureRef) -> URL? {
        switch picture {
        case .sample(let name):
            // `build/SampleFrames` is copied into the bundle as a folder.
            Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "SampleFrames")
        case .file(let url):
            url
        case .rendered:
            nil
        }
    }

    private static func key(_ picture: PictureRef, _ maxPixel: Int) -> NSString {
        switch picture {
        case .sample, .file: "\(name(picture))@\(maxPixel)" as NSString
        case .rendered(let id): "r:\(id.uuidString)" as NSString
        }
    }

    /// The picture's own name in the cache, without a size.
    private static func name(_ picture: PictureRef) -> String {
        switch picture {
        case .sample(let name): "s:\(name)"
        case .file(let url): "f:\(url.path)"
        case .rendered(let id): "r:\(id.uuidString)"
        }
    }

    /// The picture at whatever size the cache still has it, the largest
    /// first: something to draw at once while the size wanted is decoded. A
    /// page that changes the size it asks for — a pinch, a new cut — would
    /// otherwise show its ground for the length of a decode.
    func cachedAny(_ picture: PictureRef) -> UIImage? {
        if case .rendered(let id) = picture, let image = RenderedPictures.shared.image(id) { return image }
        lock.lock()
        let known = sizes[Self.name(picture)] ?? []
        let pinned = opening?.picture == picture ? opening?.image : nil
        lock.unlock()
        for size in known.sorted(by: >) {
            if let hit = cache.object(forKey: Self.key(picture, size)) { return hit.image }
        }
        return pinned
    }

    /// NSCache can evict between the press and SwiftUI's first body. One incoming photograph
    /// owns its first pixels through that handoff, even if the outgoing session caches its develop.
    func pinIfCached(_ picture: PictureRef, for frame: UUID) -> Bool {
        guard let image = cachedAny(picture) else { return false }
        pin(image, picture: picture, for: frame)
        return true
    }
    func pin(_ image: UIImage, picture: PictureRef, for frame: UUID) {
        lock.lock(); defer { lock.unlock() }
        opening = (frame, picture, image)
    }
    func unpin(_ frame: UUID) {
        lock.lock(); defer { lock.unlock() }
        if opening?.frame == frame { opening = nil }
    }

    /// A picture already in the cache, without waiting. A develop held in
    /// memory is served as it is, at its own size: it is already a picture.
    func cached(_ picture: PictureRef, maxPixel: Int) -> UIImage? {
        if case .rendered(let id) = picture { return RenderedPictures.shared.image(id) }
        return cache.object(forKey: Self.key(picture, maxPixel))?.image
    }

    /// Reopening a photo can precede its asynchronous keep on disk. Share the thumbnail byte budget
    /// and trim path with these real engine pixels, including bare develops never written to disk.
    func rememberCanvas(_ image: UIImage, frame: UUID, stamp: String, source: String) {
        guard let cg = image.cgImage else { return }
        cache.setObject(Pixels(image, stamp: stamp, source: source), forKey: "canvas:\(frame)" as NSString, cost: cg.bytesPerRow * cg.height)
    }

    func lastCanvas(_ frame: UUID) -> (image: UIImage, stamp: String, source: String)? {
        guard let entry = cache.object(forKey: "canvas:\(frame)" as NSString), let stamp = entry.stamp, let source = entry.source else { return nil }
        return (entry.image, stamp, source)
    }

    /// The picture with its long edge at `maxPixel` pixels at most.
    /// The same request twice shares one decode; a request every caller has given up on (its cell scrolled away,
    /// the task cancelled) before it started is not decoded at all.
    func image(_ picture: PictureRef, maxPixel: Int) async -> UIImage? {
        if let hit = cached(picture, maxPixel: maxPixel) { return hit }
        let key = Self.key(picture, maxPixel)
        let gaveUp = Cancelled()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
                lock.lock()
                if var entry = waiting[key] {
                    entry.wanted += 1; entry.continuations.append(continuation); waiting[key] = entry
                    lock.unlock(); return
                }
                waiting[key] = (1, [continuation])
                lock.unlock()
                workers.addOperation { [self] in
                    lock.lock(); let wanted = waiting[key]?.wanted ?? 0; lock.unlock()
                    let made = wanted > 0 ? load(picture, maxPixel: maxPixel) : nil
                    lock.lock(); let entry = waiting.removeValue(forKey: key); lock.unlock()
                    entry?.continuations.forEach { $0.resume(returning: made) }
                }
            }
        } onCancel: {
            guard gaveUp.mark() else { return }
            lock.lock()
            if var entry = waiting[key] { entry.wanted = max(0, entry.wanted - 1); waiting[key] = entry }
            lock.unlock()
        }
    }

    /// Marks one caller's cancellation once.
    private final class Cancelled: @unchecked Sendable {
        private let lock = NSLock(); private var done = false
        func mark() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
    }

    /// The same, on the calling thread. The snapshot harness uses it, so a page
    /// is complete when it is captured; a page never should.
    func load(_ picture: PictureRef, maxPixel: Int) -> UIImage? {
        #if targetEnvironment(macCatalyst)
        let perf = FilmLabPerfTour.begin("decode thumbnail")
        defer { FilmLabPerfTour.end(perf) }
        #endif
        if case .rendered(let id) = picture { return RenderedPictures.shared.image(id) }
        let key = Self.key(picture, maxPixel)
        if let hit = cache.object(forKey: key) { return hit.image }
        guard let url = Self.url(for: picture) else { return nil }
        return autoreleasepool {
            let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            guard let preview = RawPreviewColour.tile(url, source: source, longEdge: maxPixel) else { return nil }
            #if targetEnvironment(macCatalyst)
            RawE2ETrace.shared?.tile(url, edge: maxPixel, source: preview.source)
            #endif
            let cg = preview.image
            let image = UIImage(cgImage: cg)
            cache.setObject(Pixels(image), forKey: key, cost: cg.bytesPerRow * cg.height)
            lock.lock()
            sizes[Self.name(picture), default: []].insert(maxPixel)
            lock.unlock()
            return image
        }
    }

    /// A memory warning: everything goes. A tile re-decodes in a few
    /// milliseconds; a kill loses the session.
    func trim() {
        cache.removeAllObjects()
        lock.lock()
        sizes.removeAll()
        opening = nil
        lock.unlock()
    }
}

/// Develops the engine has just handed over, held for the page that asked:
/// the develop page's canvas between edits. One picture per page at most (a
/// 2,400 px canvas is 35 MB at 16 bits), put by the page's session and taken
/// away by it; emptied with the picture cache on a memory warning — the open
/// page's current develop is put back because the page holds its image anyway.
final class RenderedPictures: @unchecked Sendable {
    static let shared = RenderedPictures()
    private let lock = NSLock()
    private var images: [UUID: UIImage] = [:]

    func put(_ image: UIImage) -> PictureRef {
        let id = UUID()
        lock.lock(); images[id] = image; lock.unlock()
        return .rendered(id)
    }

    func image(_ id: UUID) -> UIImage? { lock.lock(); defer { lock.unlock() }; return images[id] }

    func restore(_ picture: PictureRef?, _ image: UIImage?) {
        guard case .rendered(let id)? = picture, let image else { return }
        lock.lock(); images[id] = image; lock.unlock()
    }

    func remove(_ picture: PictureRef?) {
        guard case .rendered(let id)? = picture else { return }
        lock.lock(); images[id] = nil; lock.unlock()
    }

    func removeAll() { lock.lock(); images.removeAll(); lock.unlock() }

    /// How many are held, for the check (`MemoryRelease.counts`).
    var count: Int { lock.lock(); defer { lock.unlock() }; return images.count }
}

/// A picture on a page: decoded at the size it is shown, never larger.
struct FramePicture: View {
    let picture: PictureRef
    /// The long edge it is drawn at, in points; the store decodes at this × the
    /// screen's scale, rounded up to a step so nearby sizes share one decode.
    let pointSize: CGFloat
    var contentMode: ContentMode = .fill

    @Environment(\.displayScale) private var scale
    @Environment(\.isSnapshot) private var isSnapshot
    /// The space a page shows it in (`CanvasGamut`): Develop's canvas, the Export page's preview.
    @Environment(\.gamutProof) private var gamutProof
    /// The page's HDR for this picture (`HDRImage`), where it gives one (the develop canvas).
    @Environment(\.hdrLook) private var hdrLook
    #if DEBUG && SPK_ENGINE
    /// The develop page's canvas draws this one (`TransitionMarks.drew`), not the browser's cells.
    @Environment(\.pageCanvas) private var pageCanvas
    #endif
    #if targetEnvironment(macCatalyst)
    @Environment(\.filmLabCanvasSource) private var canvasSource
    #endif
    @State private var loaded: (picture: PictureRef, image: UIImage)?

    private var maxPixel: Int? { PictureLoading.maxPixel(points: pointSize, scale: scale) }

    private func measuringProof<T>(_ work: () -> T) -> T {
        #if targetEnvironment(macCatalyst)
        FilmLabPerfTour.mark("canvas gamut proof", work)
        #else
        work()
        #endif
    }

    var body: some View {
        let store = ThumbnailStore.shared
        let current = loaded?.picture == picture ? loaded?.image : nil
        #if targetEnvironment(macCatalyst)
        let source = canvasSource.flatMap { $0.served == picture ? $0 : nil }
        let base = source?.frame.shownDevelop?.picture
        #else
        let base: PictureRef? = nil
        #endif
        let pixels = current ?? store.cachedAny(picture)
            ?? base.flatMap { $0 == picture ? nil : store.cachedAny($0) }
            ?? (isSnapshot ? maxPixel.flatMap { store.load(picture, maxPixel: $0) } : nil)
        ZStack {
            Theme.plot
            if let shown = pixels ?? loaded?.image {
                #if DEBUG && SPK_ENGINE
                let _ = pageCanvas ? TransitionMarks.drew(picture) : ()
                #endif
                Group {
                    if hdrLook != nil, shown.imageOrientation == .up, let cg = shown.cgImage {
                        HDRImage(image: measuringProof { GamutProof.shared.proofed(cg, gamutProof) }, contentMode: contentMode)
                    } else {
                        // Drawn by its twin for the screen where it carries one (`DisplayPicture`): a page's own picture.
                        Image(uiImage: DisplayPicture.drawn(measuringProof { GamutProof.shared.proofed(shown, gamutProof) })).resizable().aspectRatio(contentMode: contentMode)
                    }
                }
                #if targetEnvironment(macCatalyst)
                .filmLabFlightBitmap(pixels, picture: picture)
                .background {
                    if FilmLabPerfTour.enabled {
                        FilmLabPerfBitmap(picture: picture, image: shown, pixels: maxPixel)
                    }
                }
                #endif
            }
            #if targetEnvironment(macCatalyst)
            if pixels == nil, let source, store.cachedAny(source.frame.picture) != nil {
                // The thumbnail is uncut. Reuse the camera/film drawing inside the existing print crop.
                DevelopedFrameView(frame: source.cameraFrame, edit: source.edit, pointSize: pointSize, cropsPrint: false)
                    .environment(\.filmLabCanvasSource, nil)
            }
            #endif
        }
        .task(id: "\(picture)-\(maxPixel ?? 0)") {
            guard !isSnapshot, let maxPixel else { return }
            // The picture shown stays until the one for this size lands (a
            // zoom step would show the ground for the length of a decode).
            if let made = await PictureLoading.picture(picture, maxPixel: maxPixel) {
                #if DEBUG && SPK_ENGINE
                TransitionMarks.mark("picture.landed")
                #endif
                loaded = (picture, made)
            }
        }
    }
}

extension DisplayPicture {
    nonisolated(unsafe) private static var drawnKey: UInt8 = 0

    /// `image` as a view draws it: its twin for the screen where its picture carries one, else itself. Only for what is
    /// put on the screen as it is (an `Image`, a `Canvas`'s draw): whatever reads or works on the pixels — a raster, a
    /// filter, a check, an export — takes the picture itself, so the store hands out that and each view asks here.
    /// The same `UIImage` each time for the same picture.
    static func drawn(_ image: UIImage) -> UIImage {
        guard let twin = image.cgImage.flatMap(DisplayPicture.of) else { return image }
        if let kept = objc_getAssociatedObject(image, &drawnKey) as? UIImage, kept.cgImage === twin { return kept }
        let made = UIImage(cgImage: twin, scale: image.scale, orientation: image.imageOrientation)
        objc_setAssociatedObject(image, &drawnKey, made, .OBJC_ASSOCIATION_RETAIN)
        return made
    }
}

private struct IsSnapshotKey: EnvironmentKey { static let defaultValue = false }

#if DEBUG && SPK_ENGINE
private struct PageCanvasKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Inside the develop page's canvas (the transitions case's probe of the picture it drew).
    var pageCanvas: Bool {
        get { self[PageCanvasKey.self] }
        set { self[PageCanvasKey.self] = newValue }
    }
}
#endif

extension EnvironmentValues {
    /// True inside the snapshot harness: a page draws complete and still —
    /// pictures decoded at once, nothing animating.
    var isSnapshot: Bool {
        get { self[IsSnapshotKey.self] }
        set { self[IsSnapshotKey.self] = newValue }
    }
}
