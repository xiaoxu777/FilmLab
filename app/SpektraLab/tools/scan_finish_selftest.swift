// scan_finish_selftest.swift — 扫描质感's finish (`Sources/FilmEdge/FilmEdgeScanFinish.swift`), the real kernels on the GPU:
// its grain is grain. The owner, 2026-12-26, of 明显 over a dark photograph: 「这个条纹是为什么」 — the noise was
// `fract(sin(…) * 43758.5453)` in 32-bit floats, and ran into near-vertical streaks over every dark part.
//
//   swiftc -O -parse-as-library -D SCAN_FINISH_SELFTEST -o scan_finish_selftest \
//       Sources/FilmEdge/FilmEdgeScanFinish.swift tools/scan_finish_selftest.swift
//
// Held against what white noise itself does on the same number of samples (three measures, each of which sees the streaks):
//   corr  the largest correlation of a grain with another 1…24 grains off, across, down and on both diagonals
//   line  how much the mean of a whole line of grains varies (columns, rows, both diagonals), white noise's being 1
//   peak  the strongest single frequency of the spectrum over their mean
import Accelerate
import CoreImage
import Foundation

/// The model's enum for this file alone: its own looks are tuning, these are what isolates each part.
enum FilmEdgeScan {
    case clean, natural, strong, grainOnly, liftOnly
    struct Look { let lift, noise, glow, softnessDivisor: Double }
    var look: Look {
        switch self {
        case .clean: Look(lift: 0, noise: 0, glow: 0, softnessDivisor: 0)
        case .natural: Look(lift: 0.04, noise: 0.025, glow: 0.55, softnessDivisor: 2600)
        case .strong: Look(lift: 0.07, noise: 0.04, glow: 0.85, softnessDivisor: 1600)
        case .grainOnly: Look(lift: 0, noise: 0.04, glow: 0, softnessDivisor: 0)
        case .liftOnly: Look(lift: 0.07, noise: 0, glow: 0, softnessDivisor: 0)
        }
    }
}

@main
struct ScanFinishSelfTest {
    static let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])
    static let N = 512
    static var passed = 0, failed: [String] = []
    static func expect(_ ok: Bool, _ what: String) { if ok { passed += 1 } else { failed.append(what) } }

    static func flat(_ w: Int, _ h: Int, _ v: CGFloat, at origin: CGPoint = .zero) -> CIImage {
        CIImage(color: CIColor(red: v, green: v, blue: v)).cropped(to: CGRect(x: origin.x, y: origin.y, width: CGFloat(w), height: CGFloat(h)))
    }
    static func finished(_ image: CIImage, _ scan: FilmEdgeScan, _ seed: Int) -> CIImage {
        try! FilmEdgeScanFinish.shared.apply(to: image, settings: scan, seed: seed)
    }
    /// The red channel over `r`, the image's own lowest row first.
    static func pixels(_ image: CIImage, _ r: CGRect) -> [Float] {
        let w = Int(r.width), h = Int(r.height)
        var b = [Float](repeating: 0, count: w * h), out = b
        b.withUnsafeMutableBytes { context.render(image, toBitmap: $0.baseAddress!, rowBytes: w * 4, bounds: r, format: .Rf, colorSpace: nil) }
        for y in 0..<h { out.replaceSubrange(y * w..<(y + 1) * w, with: b[(h - 1 - y) * w..<(h - y) * w]) }
        return out
    }
    /// `N` × `N` grains of a canvas `long` pixels on its long side, one pixel of each (every pixel is its own grain
    /// where a grain is under a pixel), from the middle of it.
    static func grains(_ long: Int, seed: Int, _ scan: FilmEdgeScan = .grainOnly) -> [Float] {
        let h = long * 3 / 4, step = max(1, Double(long) / 2600), span = Int((Double(N) * step).rounded(.up)) + 2
        let first = (Double(long) / step - Double(N)) / 2, firstY = max(0, (Double(h) / step - Double(N)) / 2)
        let x0 = Int(first), y0 = Int(firstY)
        let px0 = Int((Double(x0) * step).rounded(.down)), py0 = Int((Double(y0) * step).rounded(.down))
        let part = pixels(finished(flat(long, h, 0.02), scan, seed), CGRect(x: px0, y: py0, width: span, height: span))
        func at(_ k: Int, _ from: Int, _ p0: Int) -> Int { min(span - 1, max(0, Int((Double(from + k) * step - 0.5).rounded(.up)) - p0)) }
        let across = (0..<N).map { vDSP_Length(at($0, x0, px0) + 1) }
        var out = [Float](repeating: 0, count: N * N)
        part.withUnsafeBufferPointer { from in out.withUnsafeMutableBufferPointer { to in
            for y in 0..<N { vDSP_vgathr(from.baseAddress! + at(y, y0, py0) * span, across, 1, to.baseAddress! + y * N, 1, vDSP_Length(N)) }
        } }
        return out
    }

    /// Less its mean, and its mean and spread. (Every loop over the grains is vDSP's: the gate builds this unoptimised.)
    static func levelled(_ v: [Float]) -> (d: [Float], mean: Double, sd: Double) {
        var mean: Float = 0, sd: Float = 0, d = v
        vDSP_normalize(v, 1, nil, 1, &mean, &sd, vDSP_Length(v.count))
        var less = -mean
        vDSP_vsadd(v, 1, &less, &d, 1, vDSP_Length(v.count))
        return (d, Double(mean), Double(sd))
    }

    static func measure(_ v: [Float]) -> (corr: Double, line: Double, peak: Double, mean: Double, sd: Double) {
        let (d, mean, sd) = levelled(v), n = vDSP_Length(N)
        // Lines: the sum of each column, each row and each diagonal (a row turned by its own number, wrapped).
        var line = 0.0
        d.withUnsafeBufferPointer { p in
            let at = p.baseAddress!
            for way in 0..<4 {
                var sums = [Float](repeating: 0, count: N)
                sums.withUnsafeMutableBufferPointer { s in
                    let to = s.baseAddress!
                    for b in 0..<N {
                        let row = at + b * N, k = way == 2 ? b : way == 3 ? (N - b) % N : 0
                        if way == 1 { vDSP_sve(row, 1, to + b, n); continue }
                        vDSP_vadd(to, 1, row + k, 1, to, 1, vDSP_Length(N - k))
                        if k > 0 { vDSP_vadd(to + N - k, 1, row, 1, to + N - k, 1, vDSP_Length(k)) }
                    }
                }
                var e: Float = 0
                vDSP_svesq(sums, 1, &e, n)
                line = max(line, Double(e) / Double(N * N) / (sd * sd))
            }
        }
        // The spectrum; and turned back, the correlation at every distance (the field wrapped round).
        let setup = vDSP_create_fftsetup(9, FFTRadix(kFFTRadix2))!, all = vDSP_Length(N * N)
        defer { vDSP_destroy_fftsetup(setup) }
        var re = d, im = [Float](repeating: 0, count: N * N), power = im, peak: Float = 0, total: Float = 0, corr: Float = 0
        re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { i in
            var c = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
            vDSP_fft2d_zip(setup, &c, 1, 0, 9, 9, FFTDirection(FFT_FORWARD))
            vDSP_zvmags(&c, 1, &power, 1, all)
            power[0] = 0
            vDSP_maxv(power, 1, &peak, all); vDSP_sve(power, 1, &total, all)
            vDSP_vclr(c.imagp, 1, all); vDSP_mmov(power, c.realp, n, n, n, n)
            vDSP_fft2d_zip(setup, &c, 1, 0, 9, 9, FFTDirection(FFT_INVERSE))
            for k in 1...24 { for (dx, dy) in [(k, 0), (0, k), (k, k), (N - k, k)] { corr = max(corr, abs(c.realp[dy * N + dx] / c.realp[0])) } }
        } }
        return (Double(corr), line, Double(peak) / (Double(total) / Double(N * N - 1)), mean, sd)
    }

    /// Screen sizes where a grain is under a pixel, about one, and export sizes; seeds small, large and bit-near.
    static let sizes = [1024, 1450, 1920, 2600, 2900, 4096, 6000, 10400]
    static let seeds = [0, 1, 40000, 65536, 1234567890, 2000000011, 2147483647]

    static func run() -> [String] {
        passed = 0; failed = []
        let results = UnsafeMutablePointer<(corr: Double, line: Double, peak: Double, mean: Double, sd: Double)>.allocate(capacity: sizes.count * seeds.count)
        defer { results.deallocate() }
        nonisolated(unsafe) let out = results
        DispatchQueue.concurrentPerform(iterations: sizes.count * seeds.count) { k in
            (out + k).initialize(to: measure(grains(sizes[k / seeds.count], seed: seeds[k % seeds.count])))
        }
        var worst = (corr: 0.0, line: 0.0, peak: 0.0)
        for k in 0..<sizes.count * seeds.count {
            let r = results[k], at = "\(sizes[k / seeds.count]) px, seed \(seeds[k % seeds.count])"
            worst = (max(worst.corr, r.corr), max(worst.line, r.line), max(worst.peak, r.peak))
            // White noise over 294 such fields: 0.010, 1.20, 17.0.
            expect(r.corr < 0.02, String(format: "no grain follows another (%@: %.3f)", at, r.corr))
            expect(r.line < 1.4, String(format: "no line of grains stands out (%@: %.2f)", at, r.line))
            expect(r.peak < 24, String(format: "no frequency stands out (%@: %.0f)", at, r.peak))
            // The strength is the look's: even over ±noise / 2, about nothing (over the field's 0.02, where `dark` is 1 − smoothstep(0, 0.12)).
            let dark = 1 - (3 - 2 * 0.02 / 0.12) * (0.02 / 0.12) * (0.02 / 0.12)
            expect(abs(r.sd / (0.04 * dark / 12.0.squareRoot()) - 1) < 0.15, String(format: "the grain is as strong as it was set (%@: %.5f)", at, r.sd))
        }
        print(String(format: "  worst of %d: corr %.3f  line %.2f  peak %.1f", sizes.count * seeds.count, worst.corr, worst.line, worst.peak))

        // One seed, one picture; another seed, another — a bit apart in either half of it.
        let a = grains(1450, seed: 77)
        expect(a == grains(1450, seed: 77), "one seed makes one picture")
        for other in [76, 78, 77 + 65536, 77 + 1 << 30] {
            let (p, _, sp) = levelled(a), (q, _, sq) = levelled(grains(1450, seed: other))
            var dot: Float = 0
            vDSP_dotpr(p, 1, q, 1, &dot, vDSP_Length(N * N))
            let c = Double(dot) / Double(N * N) / (sp * sq)
            expect(abs(c) < 0.02, "seed \(other) is another picture than 77's (\(c))")
        }
        // A grain is longEdge / 2600 wide, whole: at four pixels to a grain, its sixteen pixels are one value.
        let block = pixels(finished(flat(10400, 7800, 0.02), .grainOnly, 5), CGRect(x: 4000, y: 4000, width: 64, height: 64))
        var whole = true
        for y in 0..<64 { for x in 0..<64 { let corner = (y / 4 * 4) * 64 + x / 4 * 4; whole = whole && block[y * 64 + x] == block[corner] } }
        expect(whole, "at 10,400 px a grain is four pixels square")
        // The canvas's own corner is where the noise starts, wherever Core Image has put it.
        let moved = pixels(finished(flat(1000, 800, 0.02, at: CGPoint(x: 300, y: 170)), .strong, 9), CGRect(x: 300, y: 170, width: 200, height: 200))
        let still = pixels(finished(flat(1000, 800, 0.02), .strong, 9), CGRect(x: 0, y: 0, width: 200, height: 200))
        expect(zip(moved, still).allSatisfy { abs($0 - $1) < 1e-5 }, "the noise starts at the canvas's corner")

        // The broad lift: within its ±30 %, not one value over the canvas, and with no edge in it.
        var levels: [Float] = []
        for seed in 0..<12 {
            let lift = pixels(finished(flat(1200, 900, 0), .liftOnly, seed), CGRect(x: 0, y: 0, width: 1200, height: 900))
            var low: Float = 0, high: Float = 0, across: Float = 0, down: Float = 0
            vDSP_minv(lift, 1, &low, vDSP_Length(lift.count)); vDSP_maxv(lift, 1, &high, vDSP_Length(lift.count))
            expect(low >= 0.049 - 1e-4 && high <= 0.091 + 1e-4, "the lift keeps to 0.07 ± 30 % (seed \(seed))")
            expect(high - low > 0.01, "the lift varies over the canvas (seed \(seed))")
            var step = [Float](repeating: 0, count: lift.count)
            lift.withUnsafeBufferPointer { l in
                let at = l.baseAddress!
                for y in 0..<900 { var m: Float = 0; vDSP_vsub(at + y * 1200, 1, at + y * 1200 + 1, 1, &step, 1, 1199); vDSP_maxmgv(step, 1, &m, 1199); across = max(across, m) }
                vDSP_vsub(at, 1, at + 1200, 1, &step, 1, 1200 * 899); vDSP_maxmgv(step, 1, &down, 1200 * 899)
            }
            expect(max(across, down) < 0.0006, "the lift has no edge in it (seed \(seed): \(max(across, down)))")
            levels.append(lift[450 * 1200 + 600])
        }
        expect(Set(levels.map { ($0 * 1000).rounded() }).count >= 8, "another seed lifts another part")

        // 干净 is the picture itself; the finish leaves mid-tones and lights as they are.
        let dark = flat(1200, 900, 0.02)
        expect(finished(dark, .clean, 3) === dark, "Clean hands back the very picture it was given")
        for v in [CGFloat(0.2), 0.5] {
            let r = CGRect(x: 300, y: 300, width: 100, height: 100)
            expect(zip(pixels(finished(flat(1200, 900, v), .grainOnly, 3), r), pixels(flat(1200, 900, v), r)).allSatisfy { abs($0 - $1) < 1e-5 },
                   "no grain at \(v)")
        }
        return failed
    }

    static func main() {
        let plain = run()
        for what in plain.prefix(20) { print("  FAIL  \(what)") }
        let green = passed
        FilmEdgeScanFinish.streaks = true
        let red = run()
        print("scan finish: \(green) passed, \(plain.count) failed; the old noise turns \(red.count) red" + (red.isEmpty ? " — NOT CAUGHT" : ""))
        exit(plain.isEmpty && !red.isEmpty ? 0 : 1)
    }
}
