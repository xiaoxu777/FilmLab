//  AutoLevel.swift — Auto Level (自动校平): the straighten a picture's own lines ask for (2026-12-22).
//
//  The owner, 2026-12-21: "我希望能够有和 LR 一样的图像校正的功能，包括自动的校平等" — Lightroom's corrections,
//  automatic levelling first. And on 2026-12-22, asked whether this breaks the crop page's rule ("There should never
//  be auto crop feature"; nothing on that page looked at the picture to decide anything), the owner said go ahead:
//  **Auto Level turns the angle and nothing else.** It decides no crop, no ratio, no place: the result goes through
//  `Geometry.straightened(to:in:)`, the one angle entry point the dial and the ⌘-line use, so the crop only shrinks
//  to the largest that fits as it does for a turn of the dial, and the angle is the dial's to move on from, one step
//  of the page's Undo, and part of the one "Crop" entry Done writes. Preview, Personalize and Export all read that
//  one `angle`, so they cannot disagree about it.
//
//  ## What it looks at
//
//  The picture the crop page draws (`CropPage.picture`), at about a thousand pixels on its long edge, grey. Two
//  witnesses:
//
//  - **Its straight lines** (`segments`), found here: a line-segment detector in the manner of LSD (von Gioi et al.)
//    without its a-contrario test — pixels whose gradient is strong enough grow into regions of one edge direction,
//    and a region long, thin and full enough is a segment, its direction the principal axis of its pixels. Each
//    segment within 20° of level or of upright votes for the straighten that would make it so (`estimate`).
//  - **The horizon**, where the system's Vision finds one (`AutoLevelPicture`, the app's side): a seascape's or a
//    plain's has no hard line to vote with, and Vision's model sees it anyway.
//
//  The votes are a weighted density over −20…20° (`estimate`): a segment's weight is its length; an upright one's
//  is less, and less again the further it stands from the middle of the frame, because a camera tipped up or down
//  leans the uprights at the sides by its tip, not its roll, and only the middle ones say which way is up. The peak
//  wins, refined to the mean of the votes within a degree of it. Where Vision gives a horizon the peak nearest it is
//  taken (it settles which of two peaks the picture means), and where the lines are too few to agree, Vision's own
//  angle. Neither: nothing is changed, and the page says it found nothing to level by.
//
//  ## The frame it measures in
//
//  The straighten is an angle in the **corrected** frame (`Geometry`: the perspective first, then the oriented crop),
//  measured in its pixels — the source's own size, not the analysed picture's, which a preview may round. So a
//  segment found on the analysed picture is taken to source-normalised, through the perspective
//  (`Geometry.correctedPoint(forSource:in:)`) where there is one, and measured there; the convention is
//  `Geometry.straightenAngle(from:to:in:)`'s, so a found line and the same line drawn with ⌘ ask the same angle. The
//  answer is absolute: it does not depend on the angle the crop has now, or on its turns and flips (both act after
//  the straighten), so pressing it twice changes nothing the second time.
//
//  No view code, no UIKit, no Vision: `tools/auto_level_selftest.swift` holds every rule here.

import CoreGraphics
import Foundation

enum AutoLevel {
    /// A grey picture: `pixels[y * width + x]`, 0…1, y down.
    struct Luma: Sendable {
        let width: Int
        let height: Int
        var pixels: [Float]

        /// The long edge pictures are analysed at: enough for a tenth of a degree on a line a fifth of the frame
        /// long (its ends ~200 px apart), and a few tens of milliseconds a picture.
        static let analysedLongEdge = 1000

        /// `image` drawn grey, its long edge at most `longEdge`. Nil for an empty image.
        init?(_ image: CGImage, longEdge: Int = Luma.analysedLongEdge) {
            let w0 = image.width, h0 = image.height
            guard w0 > 0, h0 > 0 else { return nil }
            let k = min(1, Double(longEdge) / Double(max(w0, h0)))
            let w = max(1, Int((Double(w0) * k).rounded())), h = max(1, Int((Double(h0) * k).rounded()))
            var bytes = [UInt8](repeating: 0, count: w * h)
            let drawn: Bool = bytes.withUnsafeMutableBytes { raw in
                guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
                else { return false }
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            guard drawn else { return nil }
            // A bitmap context's first row is the picture's top: the rows are y down as they are.
            self.init(width: w, height: h, pixels: bytes.map { Float($0) / 255 })
        }

        init(width: Int, height: Int, pixels: [Float]) {
            self.width = width
            self.height = height
            self.pixels = pixels
        }
    }

    /// A straight line found on the analysed picture, in its pixels (y down).
    struct Segment: Equatable, Sendable {
        var a: CGPoint
        var b: CGPoint
        var length: Double { hypot(Double(b.x - a.x), Double(b.y - a.y)) }
    }

    /// Who decided an answer.
    enum Witness: String, Sendable { case lines, horizon, both }

    /// The straighten found, and how much of the picture agreed with it.
    struct Answer: Equatable, Sendable {
        /// Degrees, positive clockwise: `Geometry.angle`'s meaning. Rounded to a tenth, as the guides' Apply is.
        var angle: Double
        var witness: Witness
        /// The length of the lines that agreed, in long edges of the frame (0 where the horizon alone decided).
        var support: Double
    }

    /// The largest lean a line may have and still vote: Lightroom's Level does not reach much past this either,
    /// and a line leaning more is far more often a diagonal of the subject than a level one tipped.
    static let reach = 20.0

    // MARK: - the lines

    /// The analysed picture's straight lines.
    static func segments(in l: Luma) -> [Segment] {
        let w = l.width, h = l.height
        guard w >= 16, h >= 16, l.pixels.count == w * h else { return [] }
        let n = w * h
        let long = Double(max(w, h))

        // A light blur, [1 2 1]² / 16: a JPEG's blocks and a sensor's noise are not lines.
        var tmp = [Float](repeating: 0, count: n), s = [Float](repeating: 0, count: n)
        l.pixels.withUnsafeBufferPointer { p in
            for y in 0..<h {
                let r = y * w
                tmp[r] = p[r]; tmp[r + w - 1] = p[r + w - 1]
                for x in 1..<(w - 1) { tmp[r + x] = (p[r + x - 1] + 2 * p[r + x] + p[r + x + 1]) * 0.25 }
            }
        }
        for x in 0..<w { s[x] = tmp[x]; s[(h - 1) * w + x] = tmp[(h - 1) * w + x] }
        for y in 1..<(h - 1) {
            let r = y * w
            for x in 0..<w { s[r + x] = (tmp[r + x - w] + 2 * tmp[r + x] + tmp[r + x + w]) * 0.25 }
        }

        // Sobel, per pixel of luminance (÷ 8), and the edge's own direction as a unit vector at twice its angle
        // (the gradient's turned a quarter: cos 2a = (gy² − gx²)/m², sin 2a = −2·gx·gy/m²) — no trigonometry per
        // pixel, and the two faces of a thin line, whose gradients are opposite, are one direction.
        var mag = [Float](repeating: 0, count: n), c2 = [Float](repeating: 0, count: n), s2 = [Float](repeating: 0, count: n)
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                let gx = (s[i - w + 1] + 2 * s[i + 1] + s[i + w + 1] - s[i - w - 1] - 2 * s[i - 1] - s[i + w - 1]) * 0.125
                let gy = (s[i + w - 1] + 2 * s[i + w] + s[i + w + 1] - s[i - w - 1] - 2 * s[i - w] - s[i - w + 1]) * 0.125
                let mm = gx * gx + gy * gy
                guard mm > 0 else { continue }
                mag[i] = mm.squareRoot()
                c2[i] = (gy * gy - gx * gx) / mm
                s2[i] = -2 * gx * gy / mm
            }
        }

        // An edge a pixel steps 1.2 % of the range across, at least; seeds at twice that, strongest first.
        let grow: Float = 0.012, seed: Float = 0.024
        var seeds = [Int]()
        seeds.reserveCapacity(n / 8)
        for i in 0..<n where mag[i] > seed { seeds.append(i) }
        seeds.sort { mag[$0] > mag[$1] }

        // A pixel joins a region whose direction is within 22.5° of its own (LSD's tolerance): at twice the angle,
        // within 45°, a dot product against the region's summed vector.
        let tolerance: Float = .pi / 8
        let within = Float(cos(Double.pi / 4))
        func apart(_ a: Float, _ b: Float) -> Float {
            let d = abs(a - b).truncatingRemainder(dividingBy: .pi)
            return min(d, .pi - d)
        }
        let minLength = max(12, 0.04 * long)
        var used = [Bool](repeating: false, count: n)
        var region = [Int]()
        var found = [Segment]()
        for start in seeds where !used[start] {
            region.removeAll(keepingCapacity: true)
            used[start] = true
            region.append(start)
            var c = mag[start] * c2[start], sn = mag[start] * s2[start]
            var norm = (c * c + sn * sn).squareRoot()
            var k = 0
            while k < region.count {
                let i = region[k]; k += 1
                let x = i % w, y = i / w
                for dy in -1...1 {
                    let yy = y + dy
                    guard yy > 0, yy < h - 1 else { continue }
                    for dx in -1...1 where dx != 0 || dy != 0 {
                        let xx = x + dx
                        guard xx > 0, xx < w - 1 else { continue }
                        let j = yy * w + xx
                        guard !used[j], mag[j] > grow, c2[j] * c + s2[j] * sn > within * norm else { continue }
                        used[j] = true
                        region.append(j)
                        c += mag[j] * c2[j]; sn += mag[j] * s2[j]
                        norm = (c * c + sn * sn).squareRoot()
                    }
                }
            }
            // The region's own direction, 0…π.
            var mean = atan2(sn, c) / 2
            if mean < 0 { mean += .pi }
            guard Double(region.count) >= minLength else { continue }

            // The principal axis of the region's pixels, weighted by their gradient — twice: a short stroke of
            // the same direction that crosses a long line grows into its region, and its pixels, far off the
            // line's axis, would widen it past what a line is; the second fit is of the pixels near the first's.
            var pixels = region
            var fit: (cx: Double, cy: Double, ux: Double, uy: Double)?
            for pass in 0..<2 {
                var sw = 0.0, sx = 0.0, sy = 0.0
                for i in pixels { let m = Double(mag[i]); sw += m; sx += m * Double(i % w); sy += m * Double(i / w) }
                guard sw > 0 else { fit = nil; break }
                let cx = sx / sw, cy = sy / sw
                var xx = 0.0, yy = 0.0, xy = 0.0
                for i in pixels {
                    let m = Double(mag[i]), dx = Double(i % w) - cx, dy = Double(i / w) - cy
                    xx += m * dx * dx; yy += m * dy * dy; xy += m * dx * dy
                }
                let theta = 0.5 * atan2(2 * xy, xx - yy)
                fit = (cx, cy, cos(theta), sin(theta))
                guard pass == 0 else { break }
                // Off the axis by more than three times the median pixel's distance (and two pixels) is not the line.
                let off = pixels.map { abs(-(Double($0 % w) - cx) * sin(theta) + (Double($0 / w) - cy) * cos(theta)) }
                let median = off.sorted()[off.count / 2]
                let keep = max(2, 3 * median + 1)
                pixels = zip(pixels, off).filter { $0.1 <= keep }.map(\.0)
                guard Double(pixels.count) >= minLength else { fit = nil; break }
            }
            guard let fit else { continue }
            let (cx, cy, ux, uy) = fit
            // The axis and the edges' own direction must agree: a blob of short parallel edges is not a line.
            var axis = Float(atan2(uy, ux))
            if axis < 0 { axis += .pi }
            guard apart(axis, mean) < tolerance else { continue }
            var t0 = Double.infinity, t1 = -Double.infinity
            var across = [Double]()
            across.reserveCapacity(pixels.count)
            for i in pixels {
                let dx = Double(i % w) - cx, dy = Double(i / w) - cy
                let t = dx * ux + dy * uy
                t0 = min(t0, t); t1 = max(t1, t)
                across.append(abs(-dx * uy + dy * ux))
            }
            across.sort()
            // Its width: twice the distance that holds 95 % of its pixels, so a stray pixel does not widen it.
            let length = t1 - t0 + 1, width = 2 * across[min(across.count - 1, Int(0.95 * Double(across.count)))] + 1
            guard length >= minLength, length >= 4 * width, Double(pixels.count) >= 0.3 * length * width else { continue }
            found.append(Segment(a: CGPoint(x: cx + ux * t0 + 0.5, y: cy + uy * t0 + 0.5),
                                 b: CGPoint(x: cx + ux * t1 + 0.5, y: cy + uy * t1 + 0.5)))
        }
        return found
    }

    // MARK: - the vote

    /// One line's vote: the straighten that would make it level or upright, and how much it counts.
    struct Vote: Equatable, Sendable {
        var tilt: Double
        var weight: Double
        /// In long edges of the frame.
        var length: Double
        /// Upright on the screen (else level).
        var upright = false

        /// How far its own lean may be off, degrees: the ends of a line found to about half a pixel, at the
        /// analysed size — a window's 50-pixel edge is good to ~1°, a tower's 500 to a tenth. Each vote is spread
        /// over this in the density (`agree`), so a crowd of short edges blurs into one broad hill and a long
        /// line stands as a sharp one (measured, 2026-12-22: the Bund's short uprights spread −2…+2°, and with one
        /// width for all they made peaks that moved by a degree when the picture was cut 2 % smaller).
        var spread: Double { max(0.2, 50 / max(length * Double(Luma.analysedLongEdge), 1)) }
    }

    /// The votes of lines given **in the corrected frame's pixels** (`imageSize`, y down). `uprightIsY` says which
    /// of the frame's axes is upright on the screen: x after an odd number of quarter turns, y otherwise.
    static func votes(_ lines: [(a: CGPoint, b: CGPoint)], imageSize: CGSize, uprightIsY: Bool = true) -> [Vote] {
        let w = max(Double(imageSize.width), 1), h = max(Double(imageSize.height), 1), long = max(w, h)
        var out = [Vote]()
        for line in lines {
            let dx = Double(line.b.x - line.a.x), dy = Double(line.b.y - line.a.y)
            let length = hypot(dx, dy) / long
            guard length > 0 else { continue }
            var deg = atan2(dy, dx) * 180 / .pi
            if deg > 90 { deg -= 180 } else if deg <= -90 { deg += 180 }
            let alongX: Bool, tilt: Double
            if abs(deg) <= reach { alongX = true; tilt = deg }
            else if abs(deg) >= 90 - reach { alongX = false; tilt = deg > 0 ? deg - 90 : deg + 90 }
            else { continue }
            // Upright on the screen: the frame's y-lines, or its x-lines once turned a quarter.
            let upright = alongX != uprightIsY
            var weight: Double
            if upright {
                // An upright is upright whatever its distance from the camera; only the camera's tip leans it, and
                // the more the further it stands from the middle across the frame — so it counts for less there.
                let mx = Double(line.a.x + line.b.x) / 2, my = Double(line.a.y + line.b.y) / 2
                let off = alongX ? (my - h / 2) / h : (mx - w / 2) / w
                weight = 1.5 * length * exp(-pow(off / 0.3, 2))
            } else {
                // A level line is level only if it runs across the view: a railing, a kerb, a course of tiles going
                // away from the camera leans by its own perspective (measured, 2026-12-22, on the Bund fixture: its
                // level lines voted anywhere from −8° to +18°, its uprights within a degree). A horizon runs the
                // width of the frame; a receding line seldom does. So a level line counts by its length squared,
                // over half the frame's long edge: a horizon across the frame as much as an upright its height.
                weight = length * min(1, length / 0.5)
            }
            out.append(Vote(tilt: tilt, weight: weight, length: length, upright: upright))
        }
        return out
    }

    /// The straighten the votes agree on: the densest tilt (each vote spread by its own `spread`), refined to the
    /// mean of the votes within a degree of it.
    /// `near`, a horizon's angle, picks the peak nearest it instead of the highest. Nil when too little agrees: the
    /// lines a peak gathers must add up to a quarter of the frame's long edge and hold a fifth of all the votes.
    static func agree(_ votes: [Vote], near: Double? = nil) -> (angle: Double, support: Double)? {
        let total = votes.reduce(0) { $0 + $1.weight }
        guard total > 0 else { return nil }
        let step = 0.05
        let bins = Int((2 * reach / step).rounded()) + 1
        var density = [Double](repeating: 0, count: bins)
        for v in votes {
            let sigma = v.spread
            let lo = max(0, Int(((v.tilt - 4 * sigma + reach) / step).rounded(.down)))
            let hi = min(bins - 1, Int(((v.tilt + 4 * sigma + reach) / step).rounded(.up)))
            guard lo <= hi else { continue }
            for b in lo...hi {
                let x = -reach + Double(b) * step, z = (x - v.tilt) / sigma
                density[b] += v.weight / sigma * exp(-0.5 * z * z)
            }
        }
        // The peaks: local maxima, highest first.
        var peaks = [Int]()
        for b in 0..<bins {
            let left = b == 0 ? -1 : density[b - 1], right = b == bins - 1 ? -1 : density[b + 1]
            if density[b] > 0, density[b] >= left, density[b] > right { peaks.append(b) }
        }
        guard !peaks.isEmpty else { return nil }
        func refined(_ b: Int) -> (angle: Double, support: Double, share: Double) {
            let x = -reach + Double(b) * step
            var sw = 0.0, st = 0.0, sl = 0.0
            // The mean of the votes within a degree, each by its weight over its spread squared; the share and the
            // support by their weight and length alone.
            var pw = 0.0
            for v in votes where abs(v.tilt - x) <= 1 {
                let k = v.weight / (v.spread * v.spread)
                sw += k; st += k * v.tilt; sl += v.length; pw += v.weight
            }
            return (sw > 0 ? st / sw : x, sl, pw / total)
        }
        let ranked = peaks.sorted { density[$0] > density[$1] }
        var pick = ranked[0]
        if let near {
            // The peak nearest the horizon, of those within a degree and a half of it and at least a third as tall
            // as the tallest; none such, the tallest stands.
            let close = ranked.filter { abs(-reach + Double($0) * step - near) <= 1.5 && density[$0] >= density[ranked[0]] / 3 }
            if let c = close.min(by: { abs(-reach + Double($0) * step - near) < abs(-reach + Double($1) * step - near) }) {
                pick = c
            }
        }
        let r = refined(pick)
        guard r.support >= 0.25, r.share >= 0.2 else { return nil }
        return (r.angle, r.support)
    }

    // MARK: - the answer

    /// The straighten for a picture: its `segments` (found on a picture `analysed` pixels large that shows the whole
    /// frame) taken into the corrected frame of `geometry` on a source `imageSize` large and voted, and the horizon
    /// `horizon` (a straighten in the same convention, from Vision) where there is one. Nil: nothing to level by.
    static func answer(segments: [Segment], analysed: CGSize, imageSize: CGSize, geometry: Geometry,
                       horizon: Double?) -> Answer? {
        let lines = segments.map { corrected($0, analysed: analysed, imageSize: imageSize, geometry: geometry) }
        let odd = ((geometry.quarterTurns % 2) + 2) % 2 == 1
        let v = votes(lines, imageSize: imageSize, uprightIsY: !odd)
        let usable = horizon.flatMap { abs($0) <= reach ? $0 : nil }
        guard let found = decide(v, horizon: usable) else {
            return usable.map { Answer(angle: rounded($0), witness: .horizon, support: 0) }
        }
        let witness: Witness = usable.map { abs($0 - found.angle) <= 1.5 ? .both : .lines } ?? .lines
        return Answer(angle: rounded(found.angle), witness: witness, support: found.support)
    }

    /// The uprights and the level lines heard apart, then weighed. Uprights that agree decide: a vertical edge is
    /// vertical wherever it stands, where a level line is level only when it crosses the view (`votes`), so in a
    /// street or a skyline the level lines' peak is often a railing going away (the Bund fixture: its level lines
    /// peaked at −2.3°, its towers within a degree of level, Vision's horizon at −1.5°). The level lines decide
    /// where no uprights agree — a sea, a plain — or where the horizon stands by them and not by the uprights (a
    /// sea with a leaning mast). Where both agree, within ¾°, the answer is the mean of both.
    static func decide(_ votes: [Vote], horizon: Double?) -> (angle: Double, support: Double)? {
        let up = agree(votes.filter(\.upright), near: nil)
        let level = agree(votes.filter { !$0.upright }, near: horizon)
        guard let up else { return level }
        guard let level else { return up }
        if abs(level.angle - up.angle) <= 0.75 {
            let near = votes.filter { abs($0.tilt - (up.angle + level.angle) / 2) <= 1 }
            let w = near.reduce(0) { $0 + $1.weight }
            let mean = w > 0 ? near.reduce(0) { $0 + $1.weight * $1.tilt } / w : up.angle
            return (mean, up.support + level.support)
        }
        if let horizon, abs(level.angle - horizon) <= 1, abs(up.angle - horizon) > 1.5 { return level }
        return up
    }

    /// A segment of the analysed picture (`analysed` pixels, the whole frame) in the corrected frame's pixels: to
    /// source-normalised, then through `geometry`'s perspective, then to the source's `imageSize`.
    static func corrected(_ s: Segment, analysed: CGSize, imageSize: CGSize, geometry: Geometry) -> (a: CGPoint, b: CGPoint) {
        let aw = max(Double(analysed.width), 1), ah = max(Double(analysed.height), 1)
        let w = Double(imageSize.width), h = Double(imageSize.height)
        func map(_ p: CGPoint) -> CGPoint {
            let c = geometry.correctedPoint(forSource: CGPoint(x: Double(p.x) / aw, y: Double(p.y) / ah), in: imageSize)
            return CGPoint(x: Double(c.x) * w, y: Double(c.y) * h)
        }
        return (map(s.a), map(s.b))
    }

    /// The straighten that lays one segment level (or upright, past 45°): `Geometry.straightenAngle`'s, measured in
    /// the corrected frame. How a horizon becomes an angle.
    static func straighten(_ s: Segment, analysed: CGSize, imageSize: CGSize, geometry: Geometry) -> Double? {
        let c = corrected(s, analysed: analysed, imageSize: imageSize, geometry: geometry)
        let w = max(Double(imageSize.width), 1), h = max(Double(imageSize.height), 1)
        return Geometry.straightenAngle(from: CGPoint(x: Double(c.a.x) / w, y: Double(c.a.y) / h),
                                        to: CGPoint(x: Double(c.b.x) / w, y: Double(c.b.y) / h), in: imageSize)
    }

    /// A tenth of a degree, as the guides' Apply and the ruler's snap have it.
    static func rounded(_ degrees: Double) -> Double {
        ((degrees * 10).rounded() / 10).clamped(to: -Geometry.maxAngle...Geometry.maxAngle)
    }

    /// The crop Auto Level leaves: `geometry` straightened to the answer through the one angle entry point.
    static func applied(_ answer: Answer, to geometry: Geometry, in imageSize: CGSize) -> Geometry {
        geometry.straightened(to: answer.angle, in: imageSize)
    }
}
