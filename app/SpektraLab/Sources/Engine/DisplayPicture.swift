//  DisplayPicture.swift — the page's picture as Core Animation takes it without work: the very pixels it would make.
//
//  A page's picture is Display P3 at 16 bits (`OutputTransformer`). Core Animation takes a picture as it is made only
//  when it is in the space of the context it is drawn in; any other is drawn again on the CPU, colour-matched a pixel
//  at a time (`CA::Render::copy_image` → `create_image_by_rendering` → `CGContextDrawImage` → `vImageConvert_AnyToAny`),
//  before the frame that shows it can be committed, and the main thread waits in that commit. This app's windows are
//  sRGB contexts (measured in the app, 2026-12-22: sRGB pictures at 8 bits, 16 bits and half floats are taken as made,
//  Display P3 ones at 16 bits and half floats are not; a `CARenderer` given a Display P3 context does the reverse). So
//  every page picture cost ~33-45 ms of that for 1,920 × 1,280 on an M1 Max: 28-42 frames over 34 ms in a 2 s Print
//  Brightness drag, and a share of every photograph's opening, every switch and every edit.
//
//  So each page picture is given a twin for the screen: **that same conversion, made before the picture is handed to
//  the page** — Core Graphics' own draw of the picture into sRGB at 16 bits, which is what Core Animation does — in
//  bands on several cores (5-6 ms for 1,920 × 1,280 against 35-45 in one piece; a colour conversion is a pixel at a
//  time, so the bands are the whole, value for value: `tools/display_picture_selftest.swift`). On the window the twin
//  and the picture itself are the same to the last bit, read back at 16 bits and as a shot takes them (four RAWs,
//  every pixel of the canvas: 0 of 255, none differing). Three that were tried and are not this:
//    - the same conversion written as a Metal kernel (2 ms): 0.12 of 255 off at 16 bits, and 0.18 % of a shot's
//      pixels one step of 255 off. Not the same picture, so not used;
//    - half floats in extended sRGB, the colours outside sRGB kept: taken as made too, and a different picture on the
//      screen (15-19 of 255 in a channel, 1.3 % of a Hasselblad frame): the canvas has always shown what Core
//      Animation's conversion leaves, held to sRGB. Truer to the file, and what an export holds; whether the canvas
//      should show it is the owner's to say, not a speed-up's to slip in;
//    - 8 bits in Display P3 under a drag only (d29336af): 1.3 of 255 off and a second picture at the lift. Gone.
//
//  The twin is only what a view draws (`DisplayPicture.drawn`, asked by each view that puts the picture on the screen
//  as it is). The picture itself is unchanged and is what everything else is handed, as before: Layer 2, the
//  histogram, Enable HDR's rendition, the eyedropper, the gamut proof, a card, a raster, an export.
//
//  A check copy's `--filmlab-perf-off displaypicture` draws the 16-bit Display P3 picture itself, as 2.8.3 did.
//  `tools/display_picture_selftest.swift` holds the twin to Core Graphics' conversion in one piece, every value, and
//  to what a `CARenderer` shows of both; `tools/drag_follow_check.sh` holds the two to each other on the app's window.

import CoreGraphics
import Foundation
import ObjectiveC

final class DisplayPicture: @unchecked Sendable {
    /// How many bands a picture is converted in: the cores there are, eight at most.
    private let bands = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
    /// Twins made, for a check to read.
    nonisolated(unsafe) static var made = 0

    init() {}

    /// The twin of a page's picture: Core Graphics' own conversion of it into sRGB at 16 bits, as Core Animation makes
    /// it. Nil for any picture that is not one (only 16-bit little-endian Display P3 is), which is then drawn as it is.
    func make(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        let alpha = image.alphaInfo
        guard w > 0, h > 0, image.bitsPerComponent == 16, image.bitsPerPixel == 64,
              image.bitmapInfo.intersection(.byteOrderMask) == .byteOrder16Little,
              !image.bitmapInfo.contains(.floatComponents),
              alpha == .noneSkipLast || alpha == .premultipliedLast || alpha == .last,
              image.colorSpace?.name == CGColorSpace.displayP3,
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let rowBytes = w * 8
        guard let store = CFDataCreateMutable(nil, rowBytes * h) else { return nil }
        CFDataSetLength(store, rowBytes * h)
        guard let base = CFDataGetMutableBytePtr(store) else { return nil }
        let info = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        let n = min(bands, h)
        let failed = Failed()
        let pixels = Pixels(base)
        // Each band is the picture's own rows drawn into its own rows of the twin: nothing is scaled, nothing blended.
        DispatchQueue.concurrentPerform(iterations: n) { k in
            let y0 = h * k / n, y1 = h * (k + 1) / n
            guard y1 > y0, let part = image.cropping(to: CGRect(x: 0, y: y0, width: w, height: y1 - y0)),
                  let ctx = CGContext(data: pixels.at + y0 * rowBytes, width: w, height: y1 - y0, bitsPerComponent: 16, bytesPerRow: rowBytes,
                                      space: space, bitmapInfo: info) else { failed.set(); return }
            ctx.interpolationQuality = .none
            ctx.setBlendMode(.copy)
            ctx.draw(part, in: CGRect(x: 0, y: 0, width: w, height: y1 - y0))
        }
        guard !failed.value, let provider = CGDataProvider(data: store) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: rowBytes, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
    private struct Pixels: @unchecked Sendable { let at: UnsafeMutablePointer<UInt8>; init(_ at: UnsafeMutablePointer<UInt8>) { self.at = at } }
    private final class Failed: @unchecked Sendable {
        private let lock = NSLock(); private var flag = false
        func set() { lock.lock(); flag = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    }

    // MARK: the twin a picture carries

    nonisolated(unsafe) private static var key: UInt8 = 0

    /// Whether the views draw the twin: always, but in a check copy told to draw the picture itself
    /// (`--filmlab-perf-off displaypicture`), and while a check has switched it (`FilmLabPerfTour`'s `twin` step).
    nonisolated(unsafe) static var draws: Bool = {
        #if targetEnvironment(macCatalyst)
        guard Bundle.main.bundleIdentifier?.contains(".check.") == true,
              let i = CommandLine.arguments.firstIndex(of: "--filmlab-perf-off"), i + 1 < CommandLine.arguments.count else { return true }
        return !CommandLine.arguments[i + 1].split(separator: ",").contains("displaypicture")
        #else
        return true
        #endif
    }()

    /// Gives `image` its twin, once: on the engine's queue, before the picture is handed to the page.
    func attach(to image: CGImage) {
        guard objc_getAssociatedObject(image, &Self.key) == nil, let twin = make(image) else { return }
        objc_setAssociatedObject(image, &Self.key, twin, .OBJC_ASSOCIATION_RETAIN)
        Self.made &+= 1
    }

    /// The twin `image` carries, where the canvas is to draw it.
    static func of(_ image: CGImage) -> CGImage? {
        guard draws, let twin = objc_getAssociatedObject(image, &key) else { return nil }
        return (twin as! CGImage)
    }
}
