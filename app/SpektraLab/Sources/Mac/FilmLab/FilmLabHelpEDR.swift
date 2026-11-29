import SwiftUI

/// Both help drawings use elapsed time, so opening them starts at the first demonstration.
/// --filmlab-help-time <seconds> pauses the clock at any phase without changing the photograph.
@MainActor
enum FilmLabHelpTime {
    static let frozen: Double? = {
        guard let t = FilmLabCheckArgs.value("--filmlab-help-time").flatMap(Double.init),
              t.isFinite, t >= 0 else { return nil }
        return t
    }()
    nonisolated static func ease(_ x: Double) -> Double {
        let u = min(1, max(0, x))
        return u * u * (3 - 2 * u)
    }
}

/// A paired SDR illustration, not display headroom. The middle colours and wedge steps are identical;
/// only the highlight and shadow paints change. The right print starts and rests fully on, including t=0.
struct FilmLabEDRDemo: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var began = Date()
    private var still: Bool { reduce || FilmLabModeMotion.calmCheck }
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still || FilmLabHelpTime.frozen != nil)) { clock in
            let t = (FilmLabHelpTime.frozen ?? clock.date.timeIntervalSince(began)).truncatingRemainder(dividingBy: 8)
            // Four seconds resting on, a gentle breath to off, then back to on and another rest.
            let amount = still ? 1 : 1 - FilmLabHelpTime.ease((t - 4) / 1.2) * (1 - FilmLabHelpTime.ease((t - 5.6) / 1.2))
            let k = MacMetric.pt(1)
            VStack(spacing: 10 * k) {
                HStack(spacing: 12 * k) {
                    printSample(amount: 0, title: L("EDR off"), k: k)
                    printSample(amount: amount, title: L("EDR on"), k: k)
                }
                Text(L("Brighter highlights, deeper shadows")).font(MacMetric.font(11.5, .medium))
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12 * k)
        }
    }

    private func printSample(amount: Double, title: String, k: CGFloat) -> some View {
        VStack(spacing: 7 * k) {
            FilmLabEDRLandscape(amount: amount)
                .frame(width: 116 * k, height: 88 * k).clipped()
                .padding(5 * k).padding(.bottom, 3 * k).background(Color(hex: 0xEFECE5))
                .shadow(color: .black.opacity(0.3), radius: 3 * k, y: 2 * k)
            HStack(spacing: k) {
                ForEach(0..<7) { i in
                    // Only the end two steps move; the five middle steps are exactly the same in both prints.
                    let off = [0.19, 0.29, 0.40, 0.51, 0.62, 0.73, 0.83][i]
                    let on = i == 0 ? 0.055 : i == 6 ? 0.985 : off
                    Rectangle().fill(Color(.sRGB, white: off + (on - off) * amount, opacity: 1))
                }
            }
            .frame(width: 116 * k, height: 8 * k)
            Text(title).font(MacMetric.font(12, .semibold)).foregroundStyle(Theme.text)
        }
    }
}

/// The same small alpine lake on both papers: snow and sun, midtone rock and water, dark firs.
/// A diagram palette (not a quantitative rendering of one stock); no global contrast filter may move the middle.
private struct FilmLabEDRLandscape: View {
    let amount: Double
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            func colour(_ off: UInt32, _ on: UInt32) -> Color { Color.lerp(off, on, amount) }
            func polygon(_ points: [(Double, Double)], _ fill: Color) {
                var p = Path()
                for (i, point) in points.enumerated() {
                    let q = CGPoint(x: point.0 * w, y: point.1 * h)
                    if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
                }
                p.closeSubpath(); ctx.fill(p, with: .color(fill))
            }
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(
                Gradient(colors: [Color(hex: 0x759AA7), Color(hex: 0xC8B69B)]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: h * 0.7)))
            ctx.fill(Path(ellipseIn: CGRect(x: w * 0.72, y: h * 0.14, width: h * 0.18, height: h * 0.18)),
                     with: .color(colour(0xD7CDB7, 0xFFF3D4)))
            polygon([(0,0.60),(0.15,0.37),(0.27,0.47),(0.45,0.19),(0.69,0.51),(0.82,0.33),(1,0.55),(1,0.76),(0,0.76)], Color(hex: 0x697D86))
            let snow = colour(0xBCC4C2, 0xF7FAF1)
            polygon([(0.31,0.38),(0.45,0.19),(0.60,0.39),(0.49,0.34),(0.44,0.39),(0.40,0.32)], snow)
            polygon([(0.73,0.46),(0.82,0.33),(0.92,0.45),(0.83,0.41),(0.79,0.45)], snow)
            polygon([(0,0.66),(0.25,0.58),(0.48,0.64),(0.73,0.57),(1,0.64),(1,1),(0,1)], Color(hex: 0x6C929A))
            // Fine broken reflections echo the sun without changing the lake's midtone.
            for i in 0..<6 {
                let y = (0.69 + Double(i) * 0.035) * h
                let width = (0.05 + Double(i) * 0.012) * w
                let rect = CGRect(x: w * 0.77 - width / 2, y: y, width: width, height: h * 0.008)
                ctx.fill(Path(roundedRect: rect, cornerRadius: h * 0.004), with: .color(colour(0xB9BDB0, 0xF1EACD)))
            }
            let dark = colour(0x39464A, 0x101B1F)
            polygon([(0,0.76),(0.18,0.69),(0.33,0.82),(0.49,0.89),(0.37,1),(0,1)], dark)
            for i in 0..<8 {
                let x = Double(i) * 0.047, top = 0.47 + Double(i % 3) * 0.055
                polygon([(x,top),(x-0.045,top+0.23),(x+0.045,top+0.23)], dark)
                polygon([(x-0.005,top+0.16),(x+0.005,top+0.16),(x+0.005,0.91),(x-0.005,0.91)], dark)
            }
            polygon([(0.86,0.95),(0.90,0.85),(1,0.79),(1,1),(0.82,1)], dark)
        }
    }
}
