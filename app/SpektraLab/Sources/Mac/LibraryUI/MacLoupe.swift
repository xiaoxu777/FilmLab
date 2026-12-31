//  MacLoupe.swift — 图库's loupe (Bridge's, the owner's choice 2026-12-21): its state, and the original's pixels it shows.
//
//  A click on the viewer's picture (`BrowserViewerSplit`) opens a lens beside the spot showing the photograph at 100 %
//  (`MacLoupeLens`; the arithmetic is `MacLoupeGeometry`'s). What the lens shows is **the original's own pixels**, not
//  the viewer's preview drawn larger: a camera's embedded preview is 1,616 px on an A7R V, half size on an X1D — it
//  cannot say whether a picture is sharp.
//
//  - **Only what the lens covers is decoded**, by tiles of 512 px (`MacLoupeGeometry.tileSide`), through Apple's decode
//    as a film-off frame has it (`DigitalDecode.image`: Core Image's RAW decode, a JPEG or HEIC as its file is), into
//    Display P3 at 8 bits. Measured on the M1 Max (2026-12-21, five builds running beside it): the RAW opened in
//    55–160 ms, a 2,400 × 2,600 px region in 170–250 ms cold, a tile 8–56 ms; the decode held 150–180 MB while open
//    (A7R V, X1D II, Z 7II). Never the whole bitmap (a 61 MP render is 1.4 s and 240 MB at 8 bits).
//  - **Off the main thread**: one serial queue decodes, one tile at a time, always the one nearest the lens's centre
//    that is still wanted — a drag asks for new tiles and the ones it left behind are never made.
//  - **Let go**: the tiles (at most `tileLimit`, 64 MB) and the decode go when the lens is put away, and when another
//    photograph is looked at.
//  - **The spot is kept across photographs**: the arrows walk the roll with the lens on the same part of each frame,
//    so the frames of a burst are compared for sharpness where it matters.

import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Observation

/// What the lens decodes: a file, as Apple decodes it.
struct MacLoupeSourceKey: Hashable, Sendable {
    let url: URL
    let isRAW: Bool
    let decode: DecodeSettings
}

@MainActor
@Observable
final class MacLoupe {
    static let shared = MacLoupe()

    /// The lens is out.
    private(set) var isOpen = false
    /// Where it looks: a spot on the picture, normalised (top-left origin). Kept across photographs.
    var spot = CGPoint(x: 0.5, y: 0.5)
    /// 1, 2 or 4 (`MacLoupeGeometry.magnifications`).
    var magnification: CGFloat = 1
    /// The source the tiles are of, and its size in pixels once it is open.
    private(set) var source: MacLoupeSourceKey?
    private(set) var extent: CGSize?
    /// The decoded tiles of `source`.
    private(set) var tiles: [MacLoupeGeometry.Tile: CGImage] = [:]
    /// The source could not be decoded (a file Apple and LibRaw both refuse, a disk gone).
    private(set) var failed = false

    /// At most this many tiles kept: 64 × 1 MB.
    static let tileLimit = 64

    @ObservationIgnored private var wanted: [MacLoupeGeometry.Tile] = []
    @ObservationIgnored private var used: [MacLoupeGeometry.Tile] = []
    @ObservationIgnored private var making: MacLoupeGeometry.Tile?
    @ObservationIgnored private var opening = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let decoder = MacLoupeDecoder()
    /// Files' headers, read once: their shape (turned as the file says) and the camera's crop. Observed: the viewer
    /// has no lens for a file until its header is here.
    private var headers: [URL: CameraCrop.Reading] = [:]
    @ObservationIgnored private var headerOrder: [URL] = []

    func open(at spot: CGPoint) {
        self.spot = spot
        isOpen = true
    }

    func close() {
        guard isOpen || source != nil else { return }
        isOpen = false
        letGo()
    }

    /// The lens wants these tiles of `key` (nearest its centre first): those not kept are decoded in that order.
    func want(_ key: MacLoupeSourceKey, tiles needed: [MacLoupeGeometry.Tile]) {
        guard isOpen else { return }
        if key != source {
            letGo()
            source = key
        }
        wanted = needed
        pump()
    }

    /// A check's line (`FilmLabLibraryCheck`'s say): open, the spot, the magnification, the source and its tiles.
    var checkLine: String {
        guard isOpen else { return "off" }
        let size = extent.map { "\(Int($0.width))x\(Int($0.height))" } ?? "-"
        return String(format: "on %.2f,%.2f ×%.0f", spot.x, spot.y, magnification)
            + " \(source?.url.lastPathComponent ?? "-") \(size) tiles \(tiles.count)\(failed ? " failed" : "")"
    }

    // MARK: headers

    /// A file's header as read (nil until it is): `read(url)` reads it off the main thread.
    func header(_ url: URL) -> CameraCrop.Reading? { headers[url] }

    func readHeader(_ url: URL) async {
        guard headers[url] == nil else { return }
        guard let reading = await Task.detached(priority: .userInitiated, operation: { CameraCrop.reading(url) }).value else { return }
        headers[url] = reading
        headerOrder.append(url)
        if headerOrder.count > 256 { headers[headerOrder.removeFirst()] = nil }
    }

    // MARK: decoding

    private func letGo() {
        generation += 1
        source = nil
        extent = nil
        tiles = [:]
        used = []
        wanted = []
        making = nil
        opening = false
        failed = false
        decoder.close()
    }

    private func pump() {
        guard let key = source, !failed, making == nil, !opening else { return }
        let gen = generation
        guard let extent else {
            opening = true
            decoder.open(key) { [weak self] size in
                Task { @MainActor in
                    guard let self, self.generation == gen else { return }
                    self.opening = false
                    if let size { self.extent = size } else { self.failed = true }
                    self.pump()
                }
            }
            return
        }
        guard let next = wanted.first(where: { tiles[$0] == nil }) else { return }
        making = next
        let rect = MacLoupeGeometry.tileRect(next, extent: extent)
        decoder.tile(key, rect: rect) { [weak self] image in
            Task { @MainActor in
                guard let self, self.generation == gen else { return }
                self.making = nil
                if let image { self.keep(next, image) }
                self.pump()
            }
        }
    }

    private func keep(_ tile: MacLoupeGeometry.Tile, _ image: CGImage) {
        tiles[tile] = image
        used.removeAll { $0 == tile }
        used.append(tile)
        // The one used longest ago goes first, never one the lens wants now.
        while used.count > Self.tileLimit, let i = used.firstIndex(where: { !wanted.contains($0) }) {
            tiles[used.remove(at: i)] = nil
        }
    }
}

/// The decode: one source open at a time, one tile at a time, on its own queue.
final class MacLoupeDecoder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.filmlab.loupe", qos: .userInitiated)
    // Touched on `queue` only.
    private var key: MacLoupeSourceKey?
    private var image: CIImage?
    private var context: CIContext?
    private let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    /// Opens `key` (Apple's decode, upright), answering its size in pixels; nil where it cannot be read.
    func open(_ key: MacLoupeSourceKey, done: @escaping @Sendable (CGSize?) -> Void) {
        queue.async { [self] in
            if self.key != key {
                self.key = key
                image = DigitalDecode.image(key.url, isRAW: key.isRAW, decode: key.decode)
            }
            guard let image, !image.extent.isEmpty, !image.extent.isInfinite else { done(nil); return }
            done(image.extent.size)
        }
    }

    /// A tile of `key`: `rect` in its pixels, top-left origin, as Display P3 at 8 bits; nil where it is not open.
    func tile(_ key: MacLoupeSourceKey, rect: CGRect, done: @escaping @Sendable (CGImage?) -> Void) {
        queue.async { [self] in
            guard self.key == key, let image else { done(nil); return }
            let e = image.extent
            // Core Image's y runs upward: the tile's top is `e.maxY - rect.minY`.
            let r = CGRect(x: e.minX + rect.minX, y: e.maxY - rect.maxY, width: rect.width, height: rect.height)
            let ctx = context ?? CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
            context = ctx
            done(autoreleasepool { Self.render(image, r, ctx, p3) })
        }
    }

    /// Rendered here, into the tile's own bitmap: `createCGImage` may hand back an image Core Image renders only when
    /// it is first drawn — on the main thread, inside the lens's drawing (measured: a 61 MP "render" in 6 ms).
    private static func render(_ image: CIImage, _ r: CGRect, _ ctx: CIContext, _ space: CGColorSpace) -> CGImage? {
        let w = Int(r.width.rounded()), h = Int(r.height.rounded())
        guard w > 0, h > 0 else { return nil }
        let rowBytes = w * 4
        var data = Data(count: rowBytes * h)
        data.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            ctx.render(image, toBitmap: base, rowBytes: rowBytes, bounds: r, format: .RGBA8, colorSpace: space)
        }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Lets the decode go (Core Image's RAW pipeline holds ~150 MB while a file is open).
    func close() {
        queue.async { [self] in
            key = nil
            image = nil
            context?.clearCaches()
        }
    }
}
