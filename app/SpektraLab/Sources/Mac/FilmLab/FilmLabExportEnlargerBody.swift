import SwiftUI

/// The room supplies the only opacity envelope. Neither fixture takes a photo or a clock.
struct FilmLabExportLamp: View {
    let units: FilmLabExportWindowUnits
    var body: some View {
        Capsule().fill(LinearGradient(colors: FilmLabExportMaterials.lamp, startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottom) {
                Capsule().fill(FilmLabExportMaterials.amber.opacity(0.62))
                    .frame(width: units.pt(82), height: units.pt(2)).padding(.bottom, units.pt(8))
            }
    }
}

struct FilmLabExportCone: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.midX - rect.width * 0.10, y: 0))
            p.addLine(to: CGPoint(x: rect.midX + rect.width * 0.10, y: 0))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.closeSubpath()
        }
    }
}
