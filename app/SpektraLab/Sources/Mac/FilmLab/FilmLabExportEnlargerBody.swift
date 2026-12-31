import SwiftUI

/// The room supplies the opacity envelope; the scene says how far the lamp is on (0…1). Neither fixture takes a photo
/// or a clock.
struct FilmLabExportLamp: View {
    let units: FilmLabExportWindowUnits
    var on = 1.0
    var body: some View {
        Capsule().fill(LinearGradient(colors: FilmLabExportMaterials.lamp, startPoint: .top, endPoint: .bottom))
            .overlay(alignment: .bottom) {
                // The slit: an ember while a sheet is changed, bright while one is exposed.
                Capsule().fill(FilmLabExportMaterials.lampLight.opacity(0.30 + 0.62 * on))
                    .frame(width: units.pt(82), height: units.pt(2)).padding(.bottom, units.pt(8))
            }
    }
}

/// The light's outline from the lamp to the sheet: `top` of its width at the lamp, all of it at the sheet. Drawn
/// blurred (`FilmLabExportScene.apparatus`): it is never seen as a shape.
struct FilmLabExportCone: Shape {
    var top: CGFloat = 0.2
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.midX - rect.width * top / 2, y: 0))
            p.addLine(to: CGPoint(x: rect.midX + rect.width * top / 2, y: 0))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            p.closeSubpath()
        }
    }
}
