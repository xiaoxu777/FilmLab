// One layered kraft folder in the stage and the foot. A flying print passes behind its thick front lip.
import SwiftUI

@MainActor
struct FilmLabExportFolder: View {
    enum Layer: Equatable { case back, front, all }
    var count: Int
    var batch = false
    var check = 0.0
    var layer: Layer = .all
    private var edges: Int { count == 0 ? 0 : count == 1 ? 1 : count < 5 ? 2 : count < 20 ? 3 : count < 50 ? 4 : 5 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            if layer != .front {
                FilmLabExportFolderShell(front: false).equatable()
                ForEach(0..<edges, id: \.self) { i in
                    Path { p in
                        let y = 26 - CGFloat(i) * 2.8
                        p.move(to: CGPoint(x: 9, y: y + 0.8)); p.addLine(to: CGPoint(x: 111, y: y))
                    }
                    .stroke(Color(hex: i % 2 == 0 ? 0xEDE8D9 : 0xC6C2B6), lineWidth: 1.8)
                    .shadow(color: .black.opacity(0.22), radius: 0.4, y: 0.7)
                }
            }
            if layer != .back {
                FilmLabExportFolderShell(front: true).equatable()
                if batch && count > 0 {
                    Text(String(count)).font(.custom("CourierNewPS-BoldMT", size: 15)).kerning(0.7)
                        .foregroundStyle(Color(hex: 0x454C47).opacity(0.85))
                        .frame(width: 38, height: 22)
                        .background(Color(hex: 0xECEADE), in: RoundedRectangle(cornerRadius: 1))
                        .overlay { RoundedRectangle(cornerRadius: 1).strokeBorder(Color.white.opacity(0.25), lineWidth: 0.5) }
                        .rotationEffect(.degrees(-4))
                        .shadow(color: .black.opacity(0.2), radius: 0.5, x: 0.5, y: 0.8)
                        .position(x: 63, y: 62)
                }
                if check > 0 {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 18, height: 18).background(Theme.accent, in: Circle())
                        .scaleEffect(0.6 + 0.4 * check).opacity(check).position(x: 116, y: 4)
                }
            }
        }
        .frame(width: 120, height: 92, alignment: .topLeading)
    }
}

@MainActor
private struct FilmLabExportFolderShell: View, Equatable {
    var front: Bool
    var body: some View {
        let fibre = Image(uiImage: FilmLabExportMaterials.kraft)
        Canvas { context, _ in
            let panel: Path
            if front {
                panel = Path { p in
                    p.move(to: CGPoint(x: 2, y: 32)); p.addQuadCurve(to: CGPoint(x: 5, y: 30), control: CGPoint(x: 2, y: 30))
                    p.addLine(to: CGPoint(x: 116, y: 29)); p.addQuadCurve(to: CGPoint(x: 119, y: 32), control: CGPoint(x: 119, y: 29))
                    p.addLine(to: CGPoint(x: 119, y: 88)); p.addQuadCurve(to: CGPoint(x: 116, y: 90), control: CGPoint(x: 119, y: 90))
                    p.addLine(to: CGPoint(x: 3, y: 90)); p.addQuadCurve(to: CGPoint(x: 1, y: 87), control: CGPoint(x: 1, y: 90)); p.closeSubpath()
                }
                context.drawLayer { shadow in
                    shadow.addFilter(.blur(radius: 2.5))
                    shadow.fill(Path(roundedRect: CGRect(x: 4, y: 86, width: 115, height: 7), cornerRadius: 2), with: .color(.black.opacity(0.45)))
                }
                context.fill(Path(roundedRect: CGRect(x: 2, y: 32, width: 118, height: 60), cornerRadius: 2), with: .color(Color(hex: 0x695432)))
            } else {
                // The back is narrower, paler and slightly tilted away from the viewer.
                panel = Path { p in
                    p.move(to: CGPoint(x: 5, y: 15)); p.addLine(to: CGPoint(x: 5, y: 5))
                    p.addQuadCurve(to: CGPoint(x: 9, y: 1), control: CGPoint(x: 5, y: 1))
                    p.addLine(to: CGPoint(x: 42, y: 1)); p.addQuadCurve(to: CGPoint(x: 46, y: 5), control: CGPoint(x: 46, y: 1))
                    p.addLine(to: CGPoint(x: 46, y: 11)); p.addLine(to: CGPoint(x: 111, y: 10))
                    p.addQuadCurve(to: CGPoint(x: 115, y: 14), control: CGPoint(x: 115, y: 10))
                    p.addLine(to: CGPoint(x: 117, y: 87)); p.addLine(to: CGPoint(x: 3, y: 88)); p.closeSubpath()
                }
            }
            context.fill(panel, with: .linearGradient(Gradient(colors: front ? [Color(hex: 0xB29865), Color(hex: 0x9E8152)]
                                                                                         : [Color(hex: 0xB6A075), Color(hex: 0x9D855A)]),
                                                      startPoint: CGPoint(x: 12, y: 10), endPoint: CGPoint(x: 115, y: 92)))
            context.drawLayer { grain in
                grain.clip(to: panel); grain.draw(fibre, in: CGRect(x: 0, y: 0, width: 120, height: 92))
            }
            if front {
                var lip = Path(); lip.move(to: CGPoint(x: 4, y: 31)); lip.addLine(to: CGPoint(x: 116, y: 30))
                context.stroke(lip, with: .color(Color(hex: 0xDED1AA).opacity(0.65)), lineWidth: 0.7)
                var bottom = Path(); bottom.move(to: CGPoint(x: 4, y: 90.5)); bottom.addLine(to: CGPoint(x: 117, y: 90.5))
                context.stroke(bottom, with: .color(Color(hex: 0xD3BC8A).opacity(0.4)), lineWidth: 0.6)
            } else { context.stroke(panel, with: .color(Color(hex: 0xD8C9A3).opacity(0.3)), lineWidth: 0.5) }
        }
        .frame(width: 120, height: 92).drawingGroup()
    }
}
