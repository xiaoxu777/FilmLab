// display_picture_selftest.swift — the twin a page's picture is given for the screen (`Sources/Engine/DisplayPicture.swift`):
// what Core Graphics itself makes of the 16-bit Display P3 picture in sRGB at 16 bits, **every value** (the twin is made
// in bands on several cores; in one piece it is what Core Animation makes), colours outside sRGB held to its edge.
//
//   swiftc -O -parse-as-library -o display_picture_selftest Sources/Engine/DisplayPicture.swift tools/display_picture_selftest.swift
import CoreGraphics
import Foundation
import Metal
import QuartzCore

@main
struct DisplayPictureSelfTest {
    static var passed = 0, failed: [String] = []
    static func expect(_ ok: Bool, _ what: String) { if ok { passed += 1 } else { failed.append(what); print("  FAIL  \(what)") } }

    static func picture(_ w: Int, _ h: Int, rowBytes: Int? = nil, space: CFString = CGColorSpace.displayP3,
                        info: UInt32 = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue,
                        _ value: (Int, Int, Int) -> UInt16) -> CGImage {
        let row = rowBytes ?? w * 8
        var bytes = [UInt8](repeating: 0xAB, count: row * h)
        for y in 0..<h { for x in 0..<w { for c in 0..<4 {
            let v = c == 3 ? 65535 : value(x, y, c), i = y * row + (x * 4 + c) * 2
            bytes[i] = UInt8(v & 0xFF); bytes[i + 1] = UInt8(v >> 8)
        } } }
        return CGImage(width: w, height: h, bitsPerComponent: 16, bitsPerPixel: 64, bytesPerRow: row,
                       space: CGColorSpace(name: space)!, bitmapInfo: CGBitmapInfo(rawValue: info),
                       provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
    }
    static func words(_ image: CGImage) -> [UInt16] {
        let data = image.dataProvider!.data!, p = CFDataGetBytePtr(data)!
        var out = [UInt16](repeating: 0, count: image.width * image.height * 4)
        for y in 0..<image.height { for i in 0..<(image.width * 4) {
            let o = y * image.bytesPerRow + i * 2
            out[y * image.width * 4 + i] = UInt16(p[o]) | UInt16(p[o + 1]) << 8
        } }
        return out
    }
    /// The formula in doubles: Display P3 to sRGB, held to 0 … 1.
    static func reference(_ r: UInt16, _ g: UInt16, _ b: UInt16) -> [Int] {
        func lin(_ v: UInt16) -> Double { let x = Double(v) / 65535; return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        func enc(_ l: Double) -> Int { let a = min(1, max(0, l)); let e = a <= 0.0031308 ? a * 12.92 : 1.055 * pow(a, 1 / 2.4) - 0.055; return Int(min(1, max(0, e)) * 65535 + 0.5) }
        let R = lin(r), G = lin(g), B = lin(b)
        return [enc(1.2249401763 * R - 0.2249401763 * G), enc(-0.0420569547 * R + 1.0420569547 * G),
                enc(-0.0196375546 * R - 0.0786360456 * G + 1.0982736002 * B)]
    }

    static func main() {
        guard let device = MTLCreateSystemDefaultDevice() else { print("display picture checks: SKIPPED, no Metal device"); exit(0) }
        let maker = DisplayPicture()
        // Greys, each primary and secondary at every level, deep tones, and a spread of every other colour.
        var seed: UInt32 = 20261222
        func next() -> UInt16 { seed = seed &* 1664525 &+ 1013904223; return UInt16(truncatingIfNeeded: seed >> 12) }
        var noise = [UInt16](repeating: 0, count: 256 * 64 * 3)
        for i in noise.indices { noise[i] = next() }
        let all = picture(256, 256) { x, y, c in
            let t = UInt16(x * 257)
            switch y / 24 {
            case 0: return t
            case 1: return c == 0 ? t : 0
            case 2: return c == 1 ? t : 0
            case 3: return c == 2 ? t : 0
            case 4: return c == 2 ? 0 : t
            case 5: return c == 0 ? 0 : t
            case 6: return c == 1 ? 0 : t
            case 7: return UInt16(x * 20)
            default: return noise[((y - 192) * 256 + x) * 3 + c]
            }
        }
        guard let twin = maker.make(all) else { expect(false, "a 16-bit Display P3 picture has a twin"); finish(); return }
        expect(twin.width == 256 && twin.height == 256 && twin.bitsPerComponent == 16 && twin.bitsPerPixel == 64
               && !twin.bitmapInfo.contains(.floatComponents) && twin.colorSpace?.name == CGColorSpace.sRGB,
               "the twin is the picture's size, 16-bit integers, in sRGB")
        let made = words(twin), from = words(all)
        // What Core Graphics makes of the same picture in sRGB at 16 bits, in one piece: what Core Animation shows of it.
        func whole(_ image: CGImage) -> [UInt16] {
            var cg = [UInt16](repeating: 0, count: image.width * image.height * 4)
            cg.withUnsafeMutableBytes { buf in
                let ctx = CGContext(data: buf.baseAddress, width: image.width, height: image.height, bitsPerComponent: 16, bytesPerRow: image.width * 8,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue)!
                ctx.interpolationQuality = .none
                ctx.setBlendMode(.copy)
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            return cg
        }
        let cg = whole(all)
        var differing = 0, worstFormula = 0
        for i in 0..<(256 * 256) {
            let want = reference(from[i * 4], from[i * 4 + 1], from[i * 4 + 2])
            for c in 0..<3 {
                if made[i * 4 + c] != cg[i * 4 + c] { differing += 1 }
                worstFormula = max(worstFormula, abs(Int(made[i * 4 + c]) - want[c]))
            }
        }
        expect(differing == 0, "the twin is Core Graphics' conversion in one piece, every value (\(differing) differ)")
        expect(worstFormula <= 96, "and that is Display P3 to sRGB, held to 0 … 1, to \(worstFormula) of 65535")
        // A picture taller than wide, of a height the bands do not divide: still the whole, value for value.
        let odd = picture(37, 301) { x, y, c in noise[((y * 37 + x) * 3 + c) % noise.count] }
        if let t = maker.make(odd) { expect(words(t) == whole(odd), "bands that do not divide the picture's height are still the whole") }
        else { expect(false, "an odd-sized picture has a twin") }

        // What Core Animation shows of the two in an sRGB context (this app's windows are): the same picture. A
        // twin that kept the colours outside sRGB, or one in another space, is another picture here.
        func shown(_ image: CGImage) -> [Float] {
            let w = image.width, h = image.height
            let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            desc.usage = [.renderTarget, .shaderRead]; desc.storageMode = .shared
            let target = device.makeTexture(descriptor: desc)!
            let renderer = CARenderer(mtlTexture: target, options: [kCARendererColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
            let root = CALayer(); root.frame = CGRect(x: 0, y: 0, width: w, height: h); root.contentsScale = 1
            let pic = CALayer(); pic.frame = root.bounds; pic.contentsGravity = .resize
            pic.magnificationFilter = .nearest; pic.minificationFilter = .nearest
            root.addSublayer(pic); renderer.layer = root; renderer.bounds = root.bounds
            CATransaction.begin(); CATransaction.setDisableActions(true); pic.contents = image; CATransaction.commit(); CATransaction.flush()
            renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil); renderer.addUpdate(root.bounds); renderer.render(); renderer.endFrame()
            if let done = device.makeCommandQueue()?.makeCommandBuffer() { done.commit(); done.waitUntilCompleted() }
            var half = [UInt16](repeating: 0, count: w * h * 4)
            half.withUnsafeMutableBytes { target.getBytes($0.baseAddress!, bytesPerRow: w * 8, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0) }
            return half.map { Float(Float16(bitPattern: $0)) }
        }
        let onScreen = shown(all), twinOnScreen = shown(twin)
        var worstShown: Float = 0, sumShown = 0.0
        for i in 0..<(256 * 256) { for c in 0..<3 {
            let d = abs(onScreen[i * 4 + c] - twinOnScreen[i * 4 + c]); worstShown = max(worstShown, d); sumShown += Double(d)
        } }
        expect(worstShown == 0, "Core Animation shows the twin as it shows the picture, in an sRGB context (\(String(format: "%.2f", worstShown * 255)) of 255 apart at most, \(String(format: "%.4f", sumShown / Double(256 * 256 * 3) * 255)) on average)")

        // A colour outside sRGB is held at its edge, as the canvas has always shown it: 144, 124, 23 of 255 in Display P3
        // has no blue in sRGB (and reads 144, 124, 38 off 2.8.3's window).
        let outside = picture(4, 4) { _, _, c in [144, 124, 23][c] * 257 }
        if let t = maker.make(outside) {
            let v = words(t)
            expect(v[2] == 0, "a colour outside sRGB is held at sRGB's edge (blue \(v[2]), 0)")
            expect(abs(Int(v[0]) - reference(144 * 257, 124 * 257, 23 * 257)[0]) <= 24, "and its other channels are the matrix's")
        } else { expect(false, "a colour outside sRGB has a twin") }

        // Rows longer than the picture: read by the row.
        let padded = picture(5, 3, rowBytes: 5 * 8 + 24) { x, y, c in UInt16(x * 13000 + y * 500 + c * 90) }
        if let t = maker.make(padded) {
            let v = words(t); var wrong = 0
            for y in 0..<3 { for x in 0..<5 {
                let want = reference(UInt16(x * 13000 + y * 500), UInt16(x * 13000 + y * 500 + 90), UInt16(x * 13000 + y * 500 + 180))
                for c in 0..<3 where abs(Int(v[(y * 5 + x) * 4 + c]) - want[c]) > 24 { wrong += 1 }
            } }
            expect(wrong == 0, "a picture whose rows are padded is read by its rows (\(wrong) wrong)")
        } else { expect(false, "a padded picture has a twin") }

        // Only a page's own picture: anything else is drawn as it is.
        expect(maker.make(picture(4, 4, space: CGColorSpace.sRGB) { _, _, _ in 1000 }) == nil, "a picture that is not Display P3 has no twin")
        expect(maker.make(picture(4, 4, info: CGBitmapInfo.byteOrder16Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue) { _, _, _ in 1000 }) == nil,
               "a big-endian picture is not read as a little-endian one")
        let eight = CGImage(width: 4, height: 4, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 16, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                            provider: CGDataProvider(data: Data(count: 64) as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        expect(maker.make(eight) == nil, "an 8-bit picture has no twin")

        // The twin a picture carries, and the way back from it.
        let carried = picture(8, 8) { x, _, _ in UInt16(x * 8000) }
        expect(DisplayPicture.of(carried) == nil, "a picture carries no twin until it is given one")
        maker.attach(to: carried)
        let its = DisplayPicture.of(carried)
        expect(its != nil && its?.width == 8 && its?.colorSpace?.name == CGColorSpace.sRGB, "a picture carries its twin")
        maker.attach(to: carried)
        expect(DisplayPicture.of(carried) === its, "given once: asked again, the same twin")
        DisplayPicture.draws = false
        expect(DisplayPicture.of(carried) == nil, "switched off, the picture is drawn itself")
        DisplayPicture.draws = true
        finish()
    }

    static func finish() {
        print("display picture checks: \(passed) passed, \(failed.count) failed")
        exit(failed.isEmpty ? 0 : 1)
    }
}
