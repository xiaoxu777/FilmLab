//  sky_mask_selftest.swift — 天空 (2026-12-21): Vision's sky and `SubjectFinder.Sky`'s clean-up.
//
//      sky_mask_selftest --self-test <app/SpektraLab> <repo root>      (tools/selftests.json, id sky_mask_selftest)
//
//  A. half floats (Vision's quality-0 sky is `OneComponent16Half`) read as `VisionDetector.picture` reads them;
//  B. below the land, no sky: a lake's reflection under a full-width band is cut; a band too thin (a bridge's rail) or a
//     ceiling above the sky is not; a sky with no band below it is left as it was;
//  C. sky or nothing: a faint answer (a dark stage's 0.58) and a speck are no sky; a sky is;
//  D. the edges on the photograph: a soft rim over a sharp colour edge is narrowed by the guided filter, on the right
//     side (a flip would turn it over), and the mask far from the edge is the detector's byte for byte;
//  E. a detector with no sky (a system without the request) is `Failure.unavailable`, and a late result is dropped;
//  F. Vision on the repository's photographs, through the finder (its rendition, the request, the clean-up): the Bund
//     and the street's sky where it is and nothing below; the Iceland lake's reflection cut (raw Vision called it sky);
//     a film box no sky; the same photograph twice the same bytes. Where this system has no sky request, F says SKIP
//     in a line of its own — read it (trap 26): the run is then not a test of Vision.
//
//  `--look DIR FILE…` writes the finder's 天空 over each photograph to DIR (the picture grey, the sky orange): to look at.

import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Vision

enum DevelopStamp { static let decoder = "decode.1" }

@main struct SkyMaskSelftest {
    static var passed = 0, failed = 0, skipped = 0
    static func expect(_ ok: Bool, _ what: String) {
        if ok { passed += 1; print("ok    \(what)") } else { failed += 1; print("FAIL  \(what)") }
    }

    /// A picture of `w` × `h` whose row y is `row(y)`.
    static func rows(_ w: Int, _ h: Int, _ row: (Int) -> UInt8) -> FoundPicture {
        var b = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { let v = row(y); for x in 0..<w { b[y * w + x] = v } }
        return FoundPicture(width: w, height: h, bytes: b)
    }
    static func share(_ p: FoundPicture) -> Double { Double(p.bytes.filter { $0 >= 128 }.count) / Double(p.bytes.count) }
    static func at(_ p: FoundPicture, _ x: Double, _ y: Double) -> UInt8 {
        p.bytes[min(p.height - 1, Int(y * Double(p.height))) * p.width + min(p.width - 1, Int(x * Double(p.width)))]
    }

    /// An sRGB photograph of `w` × `h` whose pixel is `colour(x, y)`.
    static func photograph(_ w: Int, _ h: Int, _ colour: (Int, Int) -> (UInt8, UInt8, UInt8)) -> CGImage {
        var b = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { let c = colour(x, y); b[(y * w + x) * 4] = c.0; b[(y * w + x) * 4 + 1] = c.1; b[(y * w + x) * 4 + 2] = c.2 } }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: CGDataProvider(data: Data(b) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func main() async {
        if CommandLine.arguments.count > 3, CommandLine.arguments[1] == "--look" { return await look(CommandLine.arguments[2], Array(CommandLine.arguments.dropFirst(3))) }
        let args = CommandLine.arguments.filter { $0 != "--self-test" }
        let app = URL(fileURLWithPath: args.count > 1 ? args[1] : FileManager.default.currentDirectoryPath)
        let repo = args.count > 2 ? URL(fileURLWithPath: args[2]) : app.deletingLastPathComponent().deletingLastPathComponent()
        halves()
        band()
        gate()
        await edges()
        await standIns()
        await vision(app: app, repo: repo)
        print("\(passed) passed, \(failed) failed\(skipped > 0 ? ", \(skipped) SKIPPED" : "")")
        exit(failed == 0 ? 0 : 1)
    }

    /// `--look`: the finder's sky over each photograph, written for a person to look at.
    static func look(_ dir: String, _ files: [String]) async {
        let finder = SubjectFinder()
        for f in files {
            let url = URL(fileURLWithPath: f)
            guard let s = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 2048,
                                                                     kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { continue }
            let r = try? await finder.sky(FindSource(frame: UUID(), url: url, isRAW: false, decode: DecodeSettings()), again: true)
            let w = image.width, h = image.height
            let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            let d = c.data!.assumingMemoryBound(to: UInt8.self)
            let m = r.map { SubjectFinder.placed($0.picture, in: SubjectFinder.unit, width: w, height: h) }
            for i in 0..<(w * h) {
                let l = (0.3 * Float(d[i * 4]) + 0.59 * Float(d[i * 4 + 1]) + 0.11 * Float(d[i * 4 + 2])) * 0.85
                let a = Float(m?.bytes[i] ?? 0) / 255 * 0.65
                d[i * 4] = UInt8(min(255, l * (1 - a) + 255 * a)); d[i * 4 + 1] = UInt8(min(255, l * (1 - a) + 120 * a)); d[i * 4 + 2] = UInt8(min(255, l * (1 - a) + 20 * a))
            }
            let out = URL(fileURLWithPath: dir).appendingPathComponent(url.deletingPathExtension().lastPathComponent + "_sky.png")
            let dst = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(dst, c.makeImage()!, nil); CGImageDestinationFinalize(dst)
            print(r == nil ? "no sky  \(f)" : String(format: "sky %.1f %%  %@", share(r!.picture) * 100, f))
        }
    }

    // A
    static func halves() {
        let cases: [(UInt16, Float)] = [(0x0000, 0), (0x3C00, 1), (0x3800, 0.5), (0xBC00, -1), (0x3555, 0.33325195), (0x0001, 5.9604645e-8)]
        expect(cases.allSatisfy { VisionDetector.float(half: $0.0) == $0.1 }, "A half floats: 0, 1, ½, −1, ⅓, the least subnormal")
        expect(VisionDetector.float(half: 0x7C00) == .infinity && VisionDetector.float(half: 0x7E00).isNaN, "A half floats: infinity, NaN")
        // Through `picture` itself, from a half-float pixel buffer as Vision hands it.
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 4, 1, kCVPixelFormatType_OneComponent16Half, nil, &pb)
        if let pb {
            CVPixelBufferLockBaseAddress(pb, [])
            let p = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt16.self)
            p[0] = 0x0000; p[1] = 0x3800; p[2] = 0x3C00; p[3] = 0x4000   // 0, ½, 1, 2 (clamped)
            CVPixelBufferUnlockBaseAddress(pb, [])
            let got = try? VisionDetector.picture(pb)
            expect(got?.bytes == [0, 128, 255, 255], "A a half-float mask read as 8 bits: \(got?.bytes ?? [])")
        } else { expect(false, "A a half-float pixel buffer could be made") }
    }

    // B
    static func band() {
        let h = 300, w = 200, need = SubjectFinder.Sky.bandRows(h)
        // sky 0..<120, land 120..<160, the lake's reflection 160..<300
        let lake = rows(w, h) { $0 < 120 ? 250 : $0 < 160 ? 0 : 220 }
        let (cut, at) = SubjectFinder.Sky.cutBelowBand(lake)
        expect(at == 120, "B the band begins where the land does: \(at.map(String.init) ?? "none")")
        expect(cut.bytes[(119 * w)..<(120 * w)].allSatisfy { $0 == 250 } && cut.bytes[(120 * w)...].allSatisfy { $0 == 0 },
               "B the sky above it is kept, the reflection below it cut")
        // a rail of need − 1 rows across the sky is no band
        let rail = rows(w, h) { $0 >= 100 && $0 < 100 + need - 1 ? 0 : $0 < 200 ? 250 : 0 }
        let (railCut, railAt) = SubjectFinder.Sky.cutBelowBand(rail)
        expect(railAt == 200 && railCut.bytes[(150 * w)] == 250, "B a rail thinner than \(need) rows is no band: the sky under it kept")
        // a ceiling over the sky: the band is looked for only after the sky begins
        let ceiling = rows(w, h) { $0 < 40 ? 0 : $0 < 150 ? 240 : 0 }
        let (_, ceilingAt) = SubjectFinder.Sky.cutBelowBand(ceiling)
        expect(ceilingAt == 150, "B a ceiling above the sky is not its band: \(ceilingAt.map(String.init) ?? "none")")
        // sky to the bottom (a sea's horizon, no land): nothing cut
        var sea = rows(w, h) { $0 < 150 ? 250 : 0 }
        for y in 150..<h { for x in stride(from: 0, to: w, by: 50) { sea.bytes[y * w + x] = 200 } }   // 2 % of each row
        let (seaCut, seaAt) = SubjectFinder.Sky.cutBelowBand(sea)
        expect(seaAt == nil && seaCut.bytes == sea.bytes, "B a sky with no sky-free band below it is left as it was")
        // a sky-free band is under 0.5 % of a row: one pixel in 400 does not hold it open
        var speck = rows(400, h) { $0 < 120 ? 250 : $0 < 160 ? 0 : 220 }
        for y in 120..<160 { speck.bytes[y * 400 + 7] = 255 }
        expect(SubjectFinder.Sky.cutBelowBand(speck).band == 120, "B one pixel a row in the land does not hold the band open")
    }

    // C
    static func gate() {
        let w = 100, h = 100
        expect(!SubjectFinder.Sky.isSky(rows(w, h) { $0 < 60 ? 148 : 0 }), "C a faint answer (0.58 over 60 %) is no sky")
        var speck = rows(w, h) { _ in 0 }
        for i in 0..<20 { speck.bytes[i] = 255 }   // 0.2 %
        expect(!SubjectFinder.Sky.isSky(speck), "C a speck (0.2 % of the frame) is no sky")
        expect(SubjectFinder.Sky.isSky(rows(w, h) { $0 < 10 ? 255 : 0 }), "C a strip of sky (10 %) is sky")
        expect(!SubjectFinder.Sky.isSky(rows(w, h) { _ in 0 }), "C nothing is no sky")
    }

    // D
    static func edges() async {
        let w = 1200, h = 300, edge = 150
        // a dusk sky over a dark ridge, and a detector's soft rim as wide as the filter's window (r = 8 at 1200; Vision's
        // above the Iceland ridge ~1.2 % of the long edge): a ramp from 1 to 0 over rows 142…158
        let photo = photograph(w, h) { _, y in y < edge ? (70, 110, 190) : (35, 50, 45) }
        let soft = rows(w, h) { y in UInt8(max(0, min(255, (edge + 8 - y) * 255 / 16))) }
        let refined = SubjectFinder.Sky.refined(soft, photograph: photo)
        func width(_ p: FoundPicture) -> Int { (0..<h).filter { let v = p.bytes[$0 * w + w / 2]; return v > 25 && v < 230 }.count }
        expect(width(soft) >= 12 && width(refined) <= width(soft) / 2,
               "D the rim narrowed on a sharp edge: \(width(soft)) → \(width(refined)) rows between 0.1 and 0.9")
        let above = refined.bytes[(edge - 3) * w + w / 2], below = refined.bytes[(edge + 2) * w + w / 2]
        expect(above > 220 && below < 35 && soft.bytes[(edge - 3) * w + w / 2] < 210 && soft.bytes[(edge + 2) * w + w / 2] > 60,
               "D on the photograph's side: 3 rows above its edge \(soft.bytes[(edge - 3) * w + w / 2]) → \(above), 2 below \(soft.bytes[(edge + 2) * w + w / 2]) → \(below)")
        expect(refined.bytes[20 * w ..< 40 * w].allSatisfy { $0 == 255 } && refined.bytes[270 * w ..< 290 * w].allSatisfy { $0 == 0 },
               "D far from the edge the sky is all sky and the land none")
        // the haze over a ridge: Vision's 0.78–0.97 for 20 rows above a sharp edge is sky, all of it
        let haze = rows(w, h) { y in y >= edge ? 2 : y >= edge - 20 ? UInt8(200 + (edge - y) * 2) : 249 }
        let cleared = SubjectFinder.Sky.refined(haze, photograph: photo)
        expect((0..<(edge - 3)).allSatisfy { cleared.bytes[$0 * w + w / 2] >= 250 } && (edge + 3..<h).allSatisfy { cleared.bytes[$0 * w + w / 2] <= 5 },
               "D the haze over the ridge (0.78–0.97) is sky to 3 rows of the edge, the land nothing from 3 below")
        // a fog: a fade over 200 rows with no edge in the photograph stays a fade, with no step in it
        let misty = photograph(w, h) { _, y in let v = UInt8(150 + y / 6); return (v, v, v) }
        let fade = rows(w, h) { y in UInt8(max(0, min(255, (250 - y) * 255 / 200))) }
        let fog = SubjectFinder.Sky.refined(fade, photograph: misty)
        let column = (0..<h).map { Int(fog.bytes[$0 * w + w / 2]) }
        let steepest = zip(column, column.dropFirst()).map { abs($0 - $1) }.max() ?? 0
        let between = column.filter { $0 > 25 && $0 < 230 }.count
        expect(steepest <= 8 && between >= 40 && column.first == 255 && column.last == 0,
               "D a fog's fade stays a fade: \(between) rows between 0.1 and 0.9, the steepest step \(steepest)")
        // the strips are the whole: an edge across the first strip's end (row 256), against one pass over all of it
        let tall = 600, cross = 256, tw = 400
        let tallPhoto = photograph(tw, tall) { x, y in y < cross + (x % 40) / 4 ? (80, 120, 200) : (40, 60, 40) }
        let tallSoft = rows(tw, tall) { y in UInt8(max(0, min(255, (cross + 8 - y) * 255 / 16))) }
        if let strips = SubjectFinder.Sky.guidedFilter(tallSoft, photograph: tallPhoto, radius: 4) {
            let (R, G, B, P) = planes(tallPhoto, tallSoft)
            let whole = SubjectFinder.Sky.guided(R, G, B, P, width: tw, height: tall, radius: 4, epsilon: Float(SubjectFinder.Sky.epsilon))
            var worst = 0
            for i in strips.indices {
                let v: Float = min(max(whole[i], 0), 1) * 255
                worst = max(worst, abs(Int(strips[i]) - Int(v.rounded())))
            }
            expect(worst <= 1, "D the strips are one pass over the whole: the largest difference \(worst)")
        } else { expect(false, "D the guided filter drew the photograph") }
        // its time at the rendition's size (said, not graded: the machine is shared)
        let big = photograph(2048, 1366) { x, y in y < 600 + (x % 64) ? (90, 140, 220) : (30, 50, 30) }
        let bigSoft = rows(2048, 1366) { y in UInt8(max(0, min(255, (640 - y) * 255 / 60))) }
        let t = Date()
        _ = SubjectFinder.Sky.refined(bigSoft, photograph: big)
        print(String(format: "      the edges' refinement at 2048 × 1366: %.0f ms", Date().timeIntervalSince(t) * 1000))
        let flat = rows(w, h) { $0 < edge ? 255 : 0 }
        expect(SubjectFinder.Sky.refined(flat, photograph: photo).bytes.enumerated().allSatisfy { i, v in abs(Int(v) - Int(flat.bytes[i])) <= 8 },
               "D a hard mask on its own edge stays where it is (within 8 of 255)")
    }

    /// The photograph and mask as the filter's planes, 0…1.
    static func planes(_ photo: CGImage, _ p: FoundPicture) -> ([Float], [Float], [Float], [Float]) {
        let w = p.width, h = p.height
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.draw(photo, in: CGRect(x: 0, y: 0, width: w, height: h))
        let d = c.data!.assumingMemoryBound(to: UInt8.self)
        var R = [Float](repeating: 0, count: w * h), G = R, B = R
        for i in 0..<(w * h) { R[i] = Float(d[i * 4]) / 255; G[i] = Float(d[i * 4 + 1]) / 255; B[i] = Float(d[i * 4 + 2]) / 255 }
        return (R, G, B, p.bytes.map { Float($0) / 255 })
    }

    // E
    struct Fixed: MaskDetector {
        var answer: FoundPicture?
        func subject(_ image: CGImage) async throws -> FoundPicture? { nil }
        func persons(_ image: CGImage) async throws -> [FoundPicture] { [] }
        func people(_ image: CGImage) async throws -> FoundPicture? { nil }
        func sky(_ image: CGImage) async throws -> FoundPicture? { answer }
    }
    static func standIns() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sky-selftest-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("p.png")
        let photo = photograph(64, 48) { _, y in y < 20 ? (90, 140, 220) : (40, 40, 40) }
        let d = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(d, photo, nil); CGImageDestinationFinalize(d)
        let source = FindSource(frame: UUID(), url: url, isRAW: false, decode: DecodeSettings())
        do {
            _ = try await SubjectFinder(detector: UnavailableDetector()).sky(source)
            expect(false, "E a detector with no sky request is unavailable")
        } catch {
            expect((error as? SubjectFinder.Failure).map { if case .unavailable = $0 { true } else { false } } ?? false,
                   "E a detector with no sky request is unavailable: \(error)")
        }
        let finder = SubjectFinder(detector: Fixed(answer: rows(64, 48) { $0 < 20 ? 255 : 0 }))
        await finder.focus(FindTag(frame: UUID(), geometry: "image"))
        do { _ = try await finder.sky(source); expect(false, "E a result for a frame no longer open is dropped") }
        catch { expect((error as? SubjectFinder.Failure) == .dropped, "E a result for a frame no longer open is dropped") }
        await finder.focus(source.tag)
        let r = try? await finder.sky(source)
        expect(r?.mask.what == .sky && r?.mask.detector == SubjectFinder.skyDetector && r?.mask.revision == 1 && r?.picture.width == 64,
               "E the result is 天空's, its detector and revision recorded, at the rendition's size")
        let none = try? await SubjectFinder(detector: Fixed(answer: rows(64, 48) { _ in 90 })).sky(source)
        expect(none == nil, "E a faint answer lands as no sky (nil), not as a layer")
    }

    // F
    static func vision(app: URL, repo: URL) async {
        guard VisionDetector.skyAvailable else {
            skipped += 1
            print("SKIP  F Vision's sky: VNGenerateSkySegmentationRequest revision 1 is not on this system (\(SubjectFinder.system)); F did not run")
            return
        }
        let finder = SubjectFinder()
        func find(_ path: String) async -> (FoundResult?, Double) {
            let url = path.hasPrefix("docs/") || path.hasPrefix("modern_UI/") ? repo.appendingPathComponent(path) : app.appendingPathComponent(path)
            let t = Date()
            let r = try? await finder.sky(FindSource(frame: UUID(), url: url, isRAW: false, decode: DecodeSettings()), again: true)
            return (r, Date().timeIntervalSince(t))
        }
        let (bund, cold) = await find("SampleSources/overscan/plain_bund.jpg")
        if let p = bund?.picture {
            expect(p.width == 1200 && p.height == 800, "F Bund: the mask at the rendition's size, \(p.width) × \(p.height)")
            expect((0.30...0.45).contains(share(p)), String(format: "F Bund: sky %.1f %% of the frame (measured 38.5 %%)", share(p) * 100))
            expect(at(p, 0.8, 0.1) >= 230 && at(p, 0.5, 0.15) >= 230, "F Bund: the sky over the towers is sky")
            expect(at(p, 0.03, 0.3) < 64 && at(p, 0.32, 0.4) < 64, "F Bund: the tree and the Pearl's column are not")
            expect(p.bytes[(p.height * 6 / 10 * p.width)...].allSatisfy { $0 < 13 }, "F Bund: nothing below the skyline (rows 60 %…)")
        } else { expect(false, "F Bund: a sky found") }
        let (again, warm) = await find("SampleSources/overscan/plain_bund.jpg")
        expect(again?.picture.bytes == bund?.picture.bytes && again?.mask.fingerprint == bund?.mask.fingerprint,
               "F Bund twice: the same bytes")
        print(String(format: "      Bund through the finder: %.0f ms the first time (the model's load), %.0f ms again", cold * 1000, warm * 1000))
        if let p = await find("SampleSources/overscan/plain_street.jpg").0?.picture {
            expect((0.25...0.36).contains(share(p)) && at(p, 0.1, 0.1) >= 230 && at(p, 0.5, 0.8) < 13,
                   String(format: "F street: the sky over the roofs, %.1f %%, the cars not", share(p) * 100))
        } else { expect(false, "F street: a sky found") }
        // The lake: raw Vision first (what the clean-up is for), then the finder's.
        let lakeURL = repo.appendingPathComponent("docs/readme/film-velvia-50.jpg")
        if let s = CGImageSourceCreateWithURL(lakeURL as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(s, 0, nil),
           let raw = try? await VisionDetector().sky(image), let p = await find("docs/readme/film-velvia-50.jpg").0?.picture {
            let lowest = p.bytes[(p.height * 8 / 10 * p.width)...]
            expect(share(raw) > 0.70 && raw.bytes[(raw.height * 9 / 10 * raw.width)] >= 128,
                   String(format: "F lake: Vision alone calls the reflection sky (%.1f %%)", share(raw) * 100))
            expect((0.50...0.62).contains(share(p)) && lowest.allSatisfy { $0 < 13 } && at(p, 0.5, 0.2) >= 230,
                   String(format: "F lake: the clean-up cuts it (%.1f %%), the sky kept", share(p) * 100))
        } else { expect(false, "F lake: Vision and the finder answered") }
        let (box, _) = await find("modern_UI/Spektrafilm/Spektrafilm/Resources/FilmCovers/kodak_portra_400.jpg")
        expect(box == nil, "F a film box: no sky")
    }
}
