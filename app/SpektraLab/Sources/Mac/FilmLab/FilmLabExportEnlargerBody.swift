// Darkroom surfaces. All movement is a pure function of the show's clock; the texture is one cached tile.
import SwiftUI

@MainActor
struct FilmLabExportLamp: View {
    var on: Double
    var source: FilmLabExportShow.Source? = nil
    var number = 1
    var windowOn = 0.0
    var body: some View {
        ZStack(alignment: .bottom) {
            Capsule(style: .continuous)
                .fill(LinearGradient(colors: FilmLabExportMaterials.lamp, startPoint: .top, endPoint: .bottom))
                .overlay { Capsule().strokeBorder(Color.white.opacity(0.13), lineWidth: 0.75) }
                .shadow(color: .black.opacity(0.55), radius: 12, y: 5)
            Capsule().fill(LinearGradient(colors: [FilmLabExportMaterials.slot.opacity(0.18 + 0.65 * on),
                                                   FilmLabExportMaterials.slot.opacity(0.08 + 0.45 * on)],
                                         startPoint: .top, endPoint: .bottom))
                .frame(width: 108, height: 3.75)
                .shadow(color: FilmLabExportMaterials.slot.opacity(0.4 * on), radius: 5)
                .padding(.bottom, 13.5)
            // The strip feeds behind the capsule through the bottom slot. Once inside, its
            // picture is visible only through this inset glass, during the projection.
            negativeWindow.position(x: 90, y: 28)
        }
        .frame(width: 180, height: 66)
    }

    private var negativeWindow: some View {
        let original = source?.size ?? CGSize(width: 184, height: 106)
        let fit = min(48 / max(original.width, 1), 24 / max(original.height, 1))
        return RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(LinearGradient(colors: [Color(hex: 0x11100E), Color(hex: 0x25201A)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay {
                FilmLabExportPrintFace(source: source, number: number, negative: 1)
                    .scaleEffect(fit).frame(width: 48, height: 24).clipped()
                    .opacity(windowOn)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 3).strokeBorder(FilmLabExportMaterials.slot.opacity(0.08 + 0.35 * windowOn), lineWidth: 0.75)
            }
            .frame(width: 52, height: 28)
            .shadow(color: FilmLabExportMaterials.slot.opacity(0.45 * windowOn), radius: 6)
    }
}

struct FilmLabExportConeShape: Shape {
    var top: CGFloat
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.midX - top / 2, y: r.minY))
            p.addLine(to: CGPoint(x: r.midX + top / 2, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
        }
    }
}

/// Cool exposure, never a white bloom. Nine deterministic motes drift only while the cone is on.
struct FilmLabExportProjectionCone: View {
    var amount: Double
    var top: CGFloat
    var time: Double
    var body: some View {
        GeometryReader { geo in
            ZStack {
                LinearGradient(stops: [.init(color: FilmLabExportMaterials.light.opacity(0.10), location: 0),
                                       .init(color: FilmLabExportMaterials.light.opacity(0.22), location: 0.5),
                                       .init(color: FilmLabExportMaterials.light.opacity(0.10), location: 1)],
                               startPoint: .leading, endPoint: .trailing)
                    .mask(FilmLabExportConeShape(top: top)).blur(radius: 7)
                ForEach(0..<9, id: \.self) { i in
                    let age = time * (0.023 + Double(i % 3) * 0.004) + Double(i) * 0.137
                    let y = age - floor(age)
                    let x = 0.5 + 0.34 * sin(Double(i) * 2.4 + time * 0.07)
                    Circle().fill(FilmLabExportMaterials.light.opacity(0.24 * sin(.pi * y)))
                        .frame(width: i % 3 == 0 ? 1.6 : 1, height: i % 3 == 0 ? 1.6 : 1)
                        .position(x: geo.size.width * x, y: geo.size.height * y)
                }
            }
            .mask(FilmLabExportConeShape(top: top))
            .opacity(amount)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The sheet stays dark. Only a print leaving it receives room light and a white margin.
struct FilmLabExportPaper: View {
    @Environment(\.displayScale) private var displayScale
    var white = 0.0
    var shadow = 1.0
    var body: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(LinearGradient(colors: FilmLabExportMaterials.paper, startPoint: .top, endPoint: .bottom))
            .overlay {
                GeometryReader { geo in
                    LinearGradient(colors: FilmLabExportMaterials.printWhite, startPoint: .top, endPoint: .bottom)
                        .mask { Rectangle().strokeBorder(lineWidth: geo.size.width * 0.04) }
                        .opacity(white)
                }
            }
            .overlay { FilmLabExportGrain(opacity: 0.035) }
            .overlay(alignment: .top) {
                Rectangle().fill(Color.white.opacity(0.13)).frame(height: 1 / max(displayScale, 1))
                    .padding(.horizontal, 2)
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(Color.black.opacity(0.55)).frame(height: 1 / max(displayScale, 1))
                    .padding(.horizontal, 2)
            }
            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
            .shadow(color: .black.opacity(0.48 * shadow), radius: 3, y: 2)
            .shadow(color: .black.opacity(0.35 * shadow), radius: 20, y: 10)
    }
}
