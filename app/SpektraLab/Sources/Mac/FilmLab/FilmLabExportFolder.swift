// The app's flat amber folder (as on the welcome guide's export page and the installer), in the stage and the foot.
// Drawn in two layers so a print can go behind its front: back (with the tab and the tops of the prints in it),
// then front. 124 × 92 points.
import SwiftUI

@MainActor
struct FilmLabExportFolder: View {
    enum Layer: Equatable { case back, front, all }
    var count: Int
    var batch = false
    var check = 0.0
    var calm = false
    var layer: Layer = .all
    static let size = CGSize(width: 124, height: 92)
    /// How far down its front starts: what drops in goes behind it.
    static let frontTop: CGFloat = 26
    /// Paper tops showing over the front: one per print up to three.
    private var sheets: Int { min(count, 3) }

    var body: some View {
        let w = Self.size.width, h = Self.size.height
        ZStack(alignment: .topLeading) {
            if layer != .front {
                FilmLabExportFolderBack()
                    .fill(LinearGradient(colors: FilmLabExportMaterials.folderBack, startPoint: .top, endPoint: .bottom))
                    .overlay { FilmLabExportGrain(opacity: 0.03).clipShape(FilmLabExportFolderBack()) }
                    .frame(width: w, height: h)
                    .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
                ForEach(0..<sheets, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(LinearGradient(colors: FilmLabExportMaterials.printWhite, startPoint: .top, endPoint: .bottom))
                        .opacity(i == sheets - 1 ? 1 : 0.86)
                        .frame(width: w - 30 - CGFloat(i) * 6, height: 22)
                        .rotationEffect(.degrees(Double(i) * 1.6 - 1.6))
                        .position(x: w / 2 + CGFloat(i) * 3 - 3, y: Self.frontTop + 6 - CGFloat(i) * 3)
                }
            }
            if layer != .back {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: FilmLabExportMaterials.folderFront, startPoint: .top, endPoint: .bottom))
                    .overlay { FilmLabExportGrain(opacity: 0.03).clipShape(RoundedRectangle(cornerRadius: 10)) }
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                    .shadow(color: .black.opacity(0.25), radius: 3, y: -1)
                    .frame(width: w, height: h - Self.frontTop)
                    .offset(y: Self.frontTop)
                if check > 0 {
                    Image(systemName: "checkmark")
                        .font(.system(size: 22, weight: .heavy)).foregroundStyle(Theme.onSelection.opacity(0.85))
                        .scaleEffect(calm ? 1 : 0.6 + 0.4 * check).opacity(min(1, check * 1.4))
                        .position(x: w / 2, y: Self.frontTop + (h - Self.frontTop) / 2)
                }
            }
        }
        .frame(width: w, height: h, alignment: .topLeading)
    }
}

/// A folder's back: a rounded body with a tab on its top left (the welcome guide's shape).
struct FilmLabExportFolderBack: Shape {
    func path(in r: CGRect) -> Path {
        let tabW = r.width * 0.38, tabH: CGFloat = 10, rad: CGFloat = 9
        var p = Path()
        p.addRoundedRect(in: CGRect(x: r.minX, y: r.minY + tabH, width: r.width, height: r.height - tabH),
                         cornerSize: CGSize(width: rad, height: rad), style: .continuous)
        p.addRoundedRect(in: CGRect(x: r.minX, y: r.minY, width: tabW, height: tabH * 2.2),
                         cornerSize: CGSize(width: 6, height: 6), style: .continuous)
        return p
    }
}
