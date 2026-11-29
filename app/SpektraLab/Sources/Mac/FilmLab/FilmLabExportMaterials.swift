// Fixed, shared material tiles. Neither the scan clock nor a landing generates random texture.
import UIKit

@MainActor
enum FilmLabExportMaterials {
    static let paint = tile(seed: 0x51A7, kind: 0)
    static let kraft = tile(seed: 0xB6A4, kind: 1)
    static let wood = tile(seed: 0xC3D2, kind: 2)
    static func prepare() { _ = paint; _ = kraft; _ = wood }

    private static func tile(seed initial: UInt32, kind: Int) -> UIImage {
        let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: 256, height: 128), format: format).image { renderer in
            let c = renderer.cgContext
            var seed = initial
            func random() -> CGFloat {
                seed = 1664525 &* seed &+ 1013904223
                return CGFloat(seed >> 8) / CGFloat(0x00FFFFFF)
            }
            if kind == 2 {
                // Long, irregular, low-contrast laminate grain. Avoid ruler-straight repeated stripes.
                for row in 0..<95 {
                    let y = CGFloat(row) * 1.4 + random()
                    let p = CGMutablePath(); p.move(to: CGPoint(x: 0, y: y))
                    p.addCurve(to: CGPoint(x: 256, y: y + (random() - 0.5) * 6),
                               control1: CGPoint(x: 70, y: y + random() * 4),
                               control2: CGPoint(x: 185, y: y - random() * 5))
                    c.addPath(p); c.setLineWidth(0.25 + random() * 0.5)
                    c.setStrokeColor(UIColor(white: random() > 0.45 ? 0.8 : 0.06, alpha: 0.04 + random() * 0.06).cgColor)
                    c.strokePath()
                }
            } else {
                for _ in 0..<(kind == 0 ? 19000 : 6500) {
                    let x = random() * 256, y = random() * 128
                    let light = random()
                    c.setStrokeColor(UIColor(white: kind == 0 ? light : 0.24, alpha: kind == 0 ? 0.025 : 0.055).cgColor)
                    c.setLineWidth(kind == 0 ? 0.3 : 0.35)
                    c.move(to: CGPoint(x: x, y: y))
                    c.addLine(to: CGPoint(x: x + (kind == 0 ? 0.35 : 1.2 + random() * 2), y: y + (random() - 0.5)))
                    c.strokePath()
                }
            }
        }
    }
}
