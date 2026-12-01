import SwiftUI

/// The stage inserts the entering sheet between the two layers. Geometry in this drawing is
/// normalized to a 124 × 92 design; its caller supplies a window-point scale for the whole icon.
struct FilmLabExportFolder: View {
    enum Layer { case back, front, all }
    var count: Int
    var check = 0.0
    var layer: Layer = .all
    var opening = 0.0
    var edgeArrival = 1.0
    var calm = false
    // Canonical drawing units per real point, including the stage's end enlargement.
    var point: CGFloat = 1
    static let size = CGSize(width: 124, height: 92)
    static let frontTop: CGFloat = 26
    static let openDrop: CGFloat = 12

    var body: some View {
        let w = Self.size.width, h = Self.size.height
        ZStack(alignment: .topLeading) {
            if layer != .front {
                FilmLabExportFolderBack()
                    .fill(LinearGradient(colors: FilmLabExportMaterials.folderBack, startPoint: .top, endPoint: .bottom))
                RoundedRectangle(cornerRadius: 5)
                    .fill(FilmLabExportMaterials.pocket)
                    .frame(width: w - 6, height: 22)
                    .offset(x: 3, y: Self.frontTop - 2)
                    .opacity(opening)
                ForEach(0..<min(count, 4), id: \.self) { i in
                    let amount = i == count - 1 ? edgeArrival : 1
                    let above = CGFloat(8 - i) * point
                    RoundedRectangle(cornerRadius: 2)
                        .fill(FilmLabExportMaterials.stock)
                        .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(.black.opacity(0.26), lineWidth: point * 0.65) }
                        .frame(width: w * (0.67 - CGFloat(i) * 0.035), height: 18 * point)
                        .rotationEffect(.degrees([-0.8, 0.6, -0.4, 0.8][i]))
                        .position(x: w / 2 + CGFloat([-6, 5, -2, 8][i]) * point,
                                  y: Self.frontTop + 9 * point - above * (calm ? 1 : amount))
                        .opacity(amount)
                }
            }
            if layer != .back {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: FilmLabExportMaterials.folderFront, startPoint: .top, endPoint: .bottom))
                    .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.15)) }
                    .overlay {
                        FilmLabExportCheckMark().trim(from: 0, to: check)
                            .stroke(Theme.onSelection, style: StrokeStyle(lineWidth: 3.4, lineCap: .round, lineJoin: .round))
                            .frame(width: 20, height: 15).opacity(check > 0.01 ? 1 : 0)
                    }
                    .overlay { RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.12 * opening)) }
                    .frame(width: w, height: h - Self.frontTop - Self.openDrop * opening)
                    // Anchor the heel; foreshorten the face so the mouth actually opens in screen space.
                    .rotation3DEffect(.degrees(-26 * opening), axis: (x: 1, y: 0, z: 0), anchor: .bottom, perspective: 0.44)
                    .clipped()
                    .offset(y: Self.frontTop + Self.openDrop * opening)
            }
        }
        .frame(width: w, height: h, alignment: .topLeading)
    }
}

struct FilmLabExportCheckMark: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.55))
            p.addLine(to: CGPoint(x: r.minX + r.width * 0.36, y: r.maxY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        }
    }
}

struct FilmLabExportFolderBack: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.addRoundedRect(in: CGRect(x: 0, y: 10, width: r.width, height: r.height - 10),
                         cornerSize: CGSize(width: 9, height: 9))
        p.addRoundedRect(in: CGRect(x: 0, y: 0, width: r.width * 0.38, height: 22),
                         cornerSize: CGSize(width: 6, height: 6))
        return p
    }
}
