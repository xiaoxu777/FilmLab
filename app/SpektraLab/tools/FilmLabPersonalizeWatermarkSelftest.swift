// Standalone: swiftc -O -parse-as-library Sources/Mac/FilmLab/FilmLabPersonalize{Fonts,Paper}.swift \
// tools/FilmLabPersonalizeWatermarkSelftest.swift -o /tmp/filmlab-watermark-test && /tmp/filmlab-watermark-test
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main struct FilmLabPersonalizeWatermarkSelftest {
    static var assertions = 0
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        assertions += 1
        guard condition() else { fputs("FAIL: \(message)\n", stderr); exit(1) }
    }
    static func fixture(inverted: Bool = false, ink: Bool = true) -> CGImage {
        let w = 640, h = 320
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
        for y in 0..<h { for x in 0..<w {
            let lighting = 0.45 + 0.5 * Double(x) / Double(w) - 0.14 * exp(-pow((Double(x) - 430) / 95, 2))
            let noise = Double((x * 73 + y * 31) % 19 - 9) / 750
            let stroke = ink && ((x > 150 && x < 480 && abs(Double(y) - (145 + 22 * sin(Double(x) * 0.04))) < 3) ||
                (x > 178 && x < 184 && y > 85 && y < 185) || (x > 230 && x < 470 && y > 200 && y < 205) ||
                (x >= 185 && x <= 188 && y >= 72 && y <= 75) || // detached i-dot
                (x == 500 && y >= 105 && y <= 130))            // isolated one-pixel hairline
            let speck = ink && ((x == 20 && y == 20) || (x == 600 && y == 280))
            var value = stroke || speck ? lighting * 0.10 : lighting + noise
            if inverted { value = 1 - value }
            let gray = UInt8((max(0, min(1, value)) * 255).rounded()), i = (y * w + x) * 4
            bytes[i] = gray; bytes[i + 1] = gray; bytes[i + 2] = gray; bytes[i + 3] = 255
        } }
        return ctx.makeImage()!
    }
    static func alpha(_ result: FilmLabSignaturePaper.Result, x: Int, y: Int) -> UInt8 {
        let w = result.image.width, h = result.image.height
        let xx = x - Int(result.crop.minX), yy = y - Int(result.crop.minY)
        guard xx >= 0, xx < w, yy >= 0, yy < h else { return 0 }
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
        ctx.draw(result.image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.data!.assumingMemoryBound(to: UInt8.self)[(yy * w + xx) * 4 + 3]
    }
    static func main() throws {
        if CommandLine.arguments.count > 1 {
            let url = URL(fileURLWithPath: CommandLine.arguments[1])
            let source = FilmLabSignaturePaper.load(try Data(contentsOf: url))!
            let result = FilmLabSignaturePaper.extract(source, strength: 0.5)!
            print("phone source=\(source.image.width)x\(source.image.height), crop=\(result.crop), image=\(result.image.width)x\(result.image.height)")
            let output = URL(fileURLWithPath: "/tmp/filmlab-followup/phone-result.png")
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            try result.png.write(to: output)
            for amount in [0.0, 1.0] {
                let adjusted = FilmLabSignaturePaper.extract(source, strength: amount)!
                check(adjusted.image.width > 1850 && adjusted.image.width < 2000 && adjusted.image.height > 370 && adjusted.image.height < 440,
                      "phone shadow and specks remain excluded at strength \(amount)")
            }
            check(result.image.width > 1850 && result.image.width < 2000 && result.image.height > 370 && result.image.height < 440,
                  "phone photo keeps the whole signature and excludes the lower-right shadow and scattered specks")
        }
        for inverted in [false, true] {
            let image = fixture(inverted: inverted)
            let source = FilmLabSignaturePaper.prepare(image)!
            let result = FilmLabSignaturePaper.extract(source, strength: 0.5)
            check(result != nil, "ink found under uneven light, noise and inverted scans")
            check(result!.image.width < 380 && result!.image.height < 150, "only ink survives; paper and soft shadow disappear")
            check(result!.image.width > 325 && result!.image.height > 115, "all strokes survive the crop")
            check(alpha(result!, x: 186, y: 73) > 200, "detached i-dot survives component filtering")
            check(alpha(result!, x: 500, y: 115) > 200, "one-pixel hairline survives component filtering")
        }
        for strength in [0.0, 0.5, 1.0] {
            check(FilmLabSignaturePaper.extract(FilmLabSignaturePaper.prepare(fixture(ink: false))!, strength: strength) == nil,
                  "uneven noisy blank paper has no signature at strength \(strength)")
        }
        let transparent = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 800,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        transparent.setFillColor(CGColor(red: 0.2, green: 0.7, blue: 0.8, alpha: 0.5))
        transparent.fill(CGRect(x: 20, y: 20, width: 130, height: 50))
        let original = FilmLabSignaturePaper.png(transparent.makeImage()!)!
        let source = FilmLabSignaturePaper.load(original)!
        check(source.transparent, "real PNG alpha is detected")
        check(FilmLabSignaturePaper.extract(source, strength: 0.1)!.png == original, "transparent PNG kept byte-for-byte")
        check(FilmLabSignaturePaper.extract(source, strength: 0.9)!.png == original, "threshold never changes a transparent PNG")
        check(FilmLabSignaturePaper.load(Data("bad image".utf8)) == nil, "unreadable image rejected")
        let jpeg = NSMutableData()
        let dest = CGImageDestinationCreateWithData(jpeg, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, fixture(), [kCGImagePropertyOrientation: 6] as CFDictionary)
        check(CGImageDestinationFinalize(dest), "orientation fixture encoded")
        let rotated = FilmLabSignaturePaper.load(jpeg as Data)!
        check(rotated.image.width == 320 && rotated.image.height == 640, "EXIF orientation applied")
        let big = CGContext(data: nil, width: 3200, height: 800, bitsPerComponent: 8, bytesPerRow: 12800,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        big.setFillColor(CGColor(gray: 1, alpha: 1)); big.fill(CGRect(x: 0, y: 0, width: 3200, height: 800))
        let reduced = FilmLabSignaturePaper.load(FilmLabSignaturePaper.png(big.makeImage()!)!)!
        check(max(reduced.image.width, reduced.image.height) <= 2400, "large images downsample before processing")
        let all = FilmLabFonts.installed()
        check(!all.isEmpty, "font manager enumerates installed fonts")
        check(FilmLabFonts.recommended(all).count >= 8, "recommendations contain real fonts")
        let cjkSample = "小许的照片 Photo"
        let cjk = FilmLabFonts.recommended(all, words: cjkSample)
        check(cjk.first.map { FilmLabFonts.coversCJK($0.regular.id, words: cjkSample) } == true,
              "CJK recommendations start with a face that owns the requested glyphs")
        check(FilmLabFonts.recommended(all, words: "Your name").first?.id == "Baskerville", "Latin-only recommendations stay Latin first")
        check(!FilmLabFonts.coversCJK("Baskerville", words: cjkSample), "Latin fallback does not count as native CJK coverage")
        var nativeCount = 0
        for family in cjk where FilmLabFonts.coversCJK(family.regular.id, words: cjkSample) {
            nativeCount += 1
            let name = family.regular.id
            let font = CTFontCreateWithName(name as CFString, 48, nil)
            let text = "小许的照片"
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font
            ]))
            let runs = CTLineGetGlyphRuns(line) as! [CTRun]
            check(!runs.isEmpty && runs.allSatisfy {
                let actual = (CTRunGetAttributes($0) as NSDictionary)[kCTFontAttributeName] as! CTFont
                return CTFontCopyPostScriptName(actual) as String == name
            }, "\(family.id) shapes Chinese in its own face, without fallback")
            check(FilmLabFonts.image(cjkSample, postScriptName: name) != nil, "\(family.id) preview rasterises in its named face")
            print("CJK native: \(family.id) / \(name)")
        }
        check(nativeCount >= 2, "native CJK recommendation tests actually ran")
        for words in ["签名 Your name", "你好 👩🏽‍🎨 ✨", "👩🏽‍🎨", "fgyj Signature"] {
            let image = FilmLabFonts.image(words, postScriptName: "SnellRoundhand")
            check(image != nil, "CJK fallback, emoji and swashy scripts rasterise")
            let data = image!.dataProvider!.data! as Data
            let alphas = stride(from: 3, to: data.count, by: 4).map { data[$0] }
            check(alphas.contains { $0 > 0 }, "font raster is never blank")
            let w = image!.width, h = image!.height
            check((0..<w).allSatisfy { alphas[$0] == 0 && alphas[(h - 1) * w + $0] == 0 }, "no vertical glyph clipping")
            check((0..<h).allSatisfy { alphas[$0 * w] == 0 && alphas[$0 * w + w - 1] == 0 }, "no horizontal swash clipping")
        }
        check(FilmLabFonts.image("Name", postScriptName: "A-Font-That-Does-Not-Exist") == nil, "missing font does not silently rebake")
        let folder = URL(fileURLWithPath: "/tmp/filmlab-taskb-fixtures", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FilmLabSignaturePaper.png(fixture())!.write(to: folder.appendingPathComponent("signature-photo.png"))
        try original.write(to: folder.appendingPathComponent("signature-alpha.png"))
        print("PASS \(assertions) paper/font assertions; screenshot fixtures: \(folder.path)")
    }
}
