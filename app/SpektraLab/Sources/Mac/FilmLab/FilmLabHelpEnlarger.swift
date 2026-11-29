// The enlarger's two demonstrations return to centre, rest for 0.8 s, then hand over.
// Static metalwork lives in an Equatable subtree; only light, filters, print and slider cues tick.
import SwiftUI

struct FilmLabEnlargerDemo: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var began = Date()
    private var still: Bool { reduce || FilmLabModeMotion.calmCheck }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: still || FilmLabHelpTime.frozen != nil)) { clock in
            let t = still ? 0 : FilmLabHelpTime.frozen ?? clock.date.timeIntervalSince(began)
            drawing(Phase(seconds: t, still: still))
        }
    }

    private struct Phase {
        var light = 0.0, cast = 0.0
        var lightOn = 0.0, castOn = 0.0
        init(seconds: Double, still: Bool) {
            guard !still else { return }
            let t = seconds.truncatingRemainder(dividingBy: 8)
            let first = t < 4
            let u = first ? t : t - 4
            // 0 -> +1 -> -1 -> 0, zero velocity at every stop, then 0.8 s at rest.
            let v: Double
            if u < 0.8 { v = FilmLabHelpTime.ease(u / 0.8) }
            else if u < 2.4 { v = 1 - 2 * FilmLabHelpTime.ease((u - 0.8) / 1.6) }
            else if u < 3.2 { v = -1 + FilmLabHelpTime.ease((u - 2.4) / 0.8) }
            else { v = 0 }
            let on = FilmLabHelpTime.ease(u / 0.25) * (1 - FilmLabHelpTime.ease((u - 3.2) / 0.4))
            light = first ? v : 0; cast = first ? 0 : v
            lightOn = first ? on : 0; castOn = first ? 0 : on
        }
    }

    private func drawing(_ s: Phase) -> some View {
        let k = MacMetric.pt(1)
        return ZStack(alignment: .topLeading) {
            // Compact metalwork above a full 3:2 print. Left labels and right controls have their own lanes.
            FilmLabEnlargerBody(k: k).equatable()
                .scaleEffect(0.72, anchor: .topLeading).offset(x: 57 * k, y: 8 * k)
            RoundedRectangle(cornerRadius: 4 * k).stroke(Theme.accent.opacity(s.lightOn * 0.9), lineWidth: k)
                .frame(width: 47 * k, height: 27 * k).position(x: 118.2 * k, y: 28.9 * k)
            Capsule().fill(Color(hex: 0xFFE2A8).opacity(0.65 - s.light * 0.18))
                .frame(width: 27 * k, height: 2 * k)
                .shadow(color: Color.orange.opacity(0.5 + s.lightOn * 0.3), radius: 4 * k)
                .position(x: 118.2 * k, y: 39.7 * k)
            filter(.yellow, x: 105.2 + 9.4 * s.cast, k: k)
            filter(.pink, x: 131.2 + 9.4 * s.cast, k: k)
            RoundedRectangle(cornerRadius: k).fill(FilmLabEnlargerBody.metal)
                .frame(width: 49 * k, height: 1.5 * k).position(x: 118.2 * k, y: 48.3 * k)
            RoundedRectangle(cornerRadius: 2 * k).stroke(Theme.accent.opacity(s.castOn), lineWidth: k)
                .frame(width: 52 * k, height: 9 * k).position(x: 118.2 * k, y: 44.7 * k)
            // A warm lamp, yellow/magenta filtration, and a restrained exposure pulse, not a grey cone.
            Cone().fill(LinearGradient(colors: [Self.beam(s.cast).opacity(0.60 - s.light * 0.10),
                                                 Self.beam(s.cast).opacity(0.16 - s.light * 0.035)],
                                       startPoint: .top, endPoint: .bottom))
                .frame(width: 112 * k, height: 40 * k).position(x: 118.2 * k, y: 104 * k)
            // Heavy wood base and metal easel; the result has the largest uninterrupted area in the diagram.
            RoundedRectangle(cornerRadius: 4 * k)
                .fill(LinearGradient(colors: [Color(hex: 0x826044), Color(hex: 0x35261D)], startPoint: .top, endPoint: .bottom))
                .frame(width: 132 * k, height: 91 * k).position(x: 130 * k, y: 160 * k)
                .shadow(color: .black.opacity(0.5), radius: 3 * k, y: 3 * k)
            RoundedRectangle(cornerRadius: 2 * k).fill(FilmLabEnlargerBody.metal)
                .frame(width: 124 * k, height: 83 * k).position(x: 130 * k, y: 159 * k)
            Rectangle().fill(Color(hex: 0xEFECE5))
                .frame(width: 116 * k, height: 79 * k).position(x: 130 * k, y: 159 * k)
            FilmLabDemoScene().brightness(s.light * 0.18).colorMultiply(Self.cast(s.cast))
                .frame(width: 108 * k, height: 72 * k).position(x: 130 * k, y: 159 * k)
            VStack(alignment: .leading, spacing: 20.5 * k) {
                slider(L("Brightness"), value: s.light, active: s.lightOn, colour: false, k: k)
                slider(L("Yellow") + " · " + L("Magenta"), value: s.cast, active: s.castOn, colour: true, k: k)
            }
            .frame(width: 90 * k).position(x: 251 * k, y: 91 * k)
            partLabel(L("Light box", as: "enlarger help"), y: 29, end: 91, k: k)
            partLabel(L("Filters", as: "enlarger help"), y: 43, end: 82, k: k)
            partLabel(L("Negative", as: "enlarger help"), y: 57, end: 89, k: k)
            partLabel(L("Lens", as: "enlarger help"), y: 81, end: 100, k: k)
            partLabel(L("Paper"), y: 159, end: 72, k: k)
        }
        .frame(width: 300 * k, height: 212 * k)
    }

    private func partLabel(_ title: String, y: CGFloat, end: CGFloat, k: CGFloat) -> some View {
        HStack(spacing: 4 * k) {
            Text(title).font(MacMetric.font(10)).foregroundStyle(Theme.secondaryText)
                .lineLimit(1).minimumScaleFactor(0.85)
                .frame(width: 58 * k, alignment: .trailing)
            Rectangle().fill(Theme.dim.opacity(0.75)).frame(width: (end - 68) * k, height: 0.6 * k)
        }
        // Paper starts at x=76: its very short leader stops before the image; no line crosses the column.
        .frame(width: (max(end, 69) - 6) * k, alignment: .leading)
        .position(x: (6 + (max(end, 69) - 6) / 2) * k, y: y * k)
    }

    private func filter(_ colour: Color, x: Double, k: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: k).fill(colour.opacity(0.7))
            .overlay { RoundedRectangle(cornerRadius: k).strokeBorder(Color.white.opacity(0.5), lineWidth: 0.6 * k) }
            .frame(width: 22 * k, height: 5 * k).position(x: CGFloat(x) * k, y: 44.7 * k)
    }

    private static func cast(_ value: Double) -> Color {
        let yellow = max(-value, 0), magenta = max(value, 0)
        return Color(.sRGB, red: 1, green: 1 - 0.08 * yellow - 0.24 * magenta,
                     blue: 1 - 0.34 * yellow, opacity: 1)
    }

    private static func beam(_ value: Double) -> Color {
        Color.lerp(0xFFD071, value < 0 ? 0xFFCC32 : 0xF494C6, abs(value) * 0.85)
    }

    private func slider(_ title: String, value: Double, active: Double, colour: Bool, k: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8 * k) {
            Text(title).font(MacMetric.font(11.5, .semibold)).foregroundStyle(Theme.text)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            ZStack {
                Capsule().fill(Theme.field).frame(height: 3 * k)
                if colour {
                    Capsule().fill(LinearGradient(colors: [.yellow.opacity(0.8), .pink.opacity(0.8)],
                                                   startPoint: .leading, endPoint: .trailing)).frame(height: 3 * k)
                } else {
                    Capsule().fill(Theme.accent).frame(width: abs(CGFloat(value)) * 39.5 * k, height: 3 * k)
                        .offset(x: CGFloat(value) * 19.75 * k)
                }
                Circle().fill(Color.white).frame(width: 11 * k, height: 11 * k)
                    .shadow(color: .black.opacity(0.5), radius: 1.5 * k, y: k)
                    .offset(x: CGFloat(value) * 39.5 * k)
            }.frame(height: 12 * k)
        }.opacity(0.5 + 0.5 * active)
    }

    private struct Cone: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.midX - r.width * 0.13, y: r.minY))
            p.addLine(to: CGPoint(x: r.midX + r.width * 0.13, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath(); return p
        }
    }
}

/// Fixed geometry, gradients and shadows are not rebuilt by TimelineView's changing phase.
private struct FilmLabEnlargerBody: View, Equatable {
    let k: CGFloat
    static let metal = LinearGradient(colors: [Color(hex: 0x35383C), Color(hex: 0xC6CDD0), Color(hex: 0x646B70),
                                               Color(hex: 0xE0E3E2), Color(hex: 0x42484D)],
                                      startPoint: .leading, endPoint: .trailing)
    var body: some View {
        ZStack {
            // Chrome column, toothed rail, carriage arm and knurled height knob.
            metalPart(14, 146, 147, 80)
            Rectangle().fill(Color.black.opacity(0.6)).frame(width: 3 * k, height: 117 * k).position(x: 141 * k, y: 73 * k)
            ForEach(0..<19) { i in
                Rectangle().fill(Color.white.opacity(0.4)).frame(width: 4 * k, height: k)
                    .position(x: 141 * k, y: CGFloat(16 + i * 6) * k)
            }
            metalPart(42, 10, 129, 39)
            Circle().fill(Self.metal).overlay { Circle().strokeBorder(Color.black.opacity(0.7), lineWidth: 3 * k) }
                .frame(width: 17 * k, height: 17 * k).position(x: 160 * k, y: 40 * k)
            metalPart(30, 8, 147, 136)
            // Enamel lamp house with chrome shoulders and ventilation slots.
            RoundedRectangle(cornerRadius: 7 * k).fill(LinearGradient(colors: [Color(hex: 0x676B6C), Color(hex: 0x25292D)],
                                                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay { RoundedRectangle(cornerRadius: 7 * k).strokeBorder(Color.white.opacity(0.25), lineWidth: k) }
                .frame(width: 64 * k, height: 36 * k).position(x: 85 * k, y: 29 * k)
                .shadow(color: .black.opacity(0.6), radius: 3 * k, x: 2 * k, y: 3 * k)
            ForEach(0..<6) { i in
                Capsule().fill(Color.black.opacity(0.75)).frame(width: 4 * k, height: 11 * k)
                    .position(x: CGFloat(65 + i * 8) * k, y: 23 * k)
            }
            metalPart(66, 8, 85, 51)
            // Negative carrier: orange film visible between two metal plates, with an image on it.
            metalPart(74, 5, 85, 60)
            Rectangle().fill(Color(hex: 0xC26E32)).frame(width: 67 * k, height: 7 * k).position(x: 85 * k, y: 65 * k)
            FilmLabDemoScene().colorInvert().colorMultiply(Color(hex: 0xF2A766))
                .frame(width: 33 * k, height: 7 * k).position(x: 85 * k, y: 65 * k)
            metalPart(74, 3, 85, 70)
            // Pleated leather bellows, with a highlight along each folded edge.
            ForEach(0..<6) { i in
                let w = CGFloat(i % 2 == 0 ? 47 : 39)
                RoundedRectangle(cornerRadius: k).fill(LinearGradient(colors: [Color(hex: 0x565250), Color(hex: 0x151414)],
                                                                                     startPoint: .top, endPoint: .bottom))
                    .frame(width: w * k, height: 4 * k).position(x: 85 * k, y: CGFloat(73 + i * 4) * k)
            }
            // Lens barrel, machined rings, dark glass and its rim.
            metalPart(35, 10, 85, 100)
            metalPart(43, 3, 85, 96)
            metalPart(40, 3, 85, 104)
            Ellipse().fill(Color(hex: 0x242E38)).overlay { Ellipse().strokeBorder(Color(hex: 0x97A1A7), lineWidth: k) }
                .frame(width: 31 * k, height: 5 * k).position(x: 85 * k, y: 107 * k)
        }.frame(width: 300 * k, height: 188 * k)
    }

    private func metalPart(_ w: CGFloat, _ h: CGFloat, _ x: CGFloat, _ y: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: k).fill(Self.metal)
            .overlay { RoundedRectangle(cornerRadius: k).strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5 * k) }
            .frame(width: w * k, height: h * k).position(x: x * k, y: y * k)
    }
}

/// The small landscape the help drawings print: a sky, a low sun, two ridges. Any size.
struct FilmLabDemoScene: View {
    var body: some View {
        GeometryReader { room in
            let w = room.size.width, h = room.size.height
            ZStack {
                LinearGradient(colors: [Color(hex: 0xEAC9A2), Color(hex: 0xC2B6AB), Color(hex: 0x93A5B1)],
                               startPoint: .top, endPoint: .bottom)
                Circle().fill(Color(hex: 0xF6D6A8)).frame(width: h * 0.34, height: h * 0.34)
                    .position(x: w * 0.68, y: h * 0.36)
                Ridge(left: 0.60, peak: 0.44, right: 0.66).fill(Color(hex: 0x7391A6))
                Ridge(left: 0.86, peak: 0.70, right: 0.76).fill(Color(hex: 0x495B6B))
            }
            .frame(width: w, height: h)
            .clipped()
        }
    }

    /// A ridge across the frame: its height at the left edge, at its crest a third in, and at the right edge (0 top … 1 bottom).
    private struct Ridge: Shape {
        let left: CGFloat, peak: CGFloat, right: CGFloat
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * left))
            p.addQuadCurve(to: CGPoint(x: r.minX + r.width * 0.55, y: r.minY + r.height * (peak + right) / 2),
                           control: CGPoint(x: r.minX + r.width * 0.28, y: r.minY + r.height * (peak - 0.08)))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY + r.height * right),
                           control: CGPoint(x: r.minX + r.width * 0.8, y: r.minY + r.height * (right - 0.1)))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
            return p
        }
    }
}
