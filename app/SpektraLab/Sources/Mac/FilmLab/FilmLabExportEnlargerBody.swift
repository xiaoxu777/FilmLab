// Static 460 × 340 metalwork, rasterised as one Equatable layer. Light/paper/negatives live outside it.
import SwiftUI
import UIKit

@MainActor
struct FilmLabExportEnlargerBody: View, Equatable {
    var body: some View {
        let tile = Image(uiImage: FilmLabExportMaterials.paint)
        let wood = Image(uiImage: FilmLabExportMaterials.wood)
        Canvas { context, _ in
            func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat = 0) -> Path {
                Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: radius)
            }
            func solid(_ p: Path, _ hex: UInt32, _ alpha: Double = 1) {
                context.fill(p, with: .color(Color(hex: hex).opacity(alpha)))
            }
            func line(_ x: CGFloat, _ y: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ hex: UInt32, _ width: CGFloat = 0.6, _ alpha: Double = 1) {
                var p = Path(); p.move(to: CGPoint(x: x, y: y)); p.addLine(to: CGPoint(x: x2, y: y2))
                context.stroke(p, with: .color(Color(hex: hex).opacity(alpha)), lineWidth: width)
            }
            func gradient(_ p: Path, _ colours: [UInt32], _ from: CGPoint, _ to: CGPoint) {
                context.fill(p, with: .linearGradient(Gradient(colors: colours.map { Color(hex: $0) }), startPoint: from, endPoint: to))
            }
            func metal(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat = 1) {
                gradient(rect(x, y, w, h, radius), [0x303537, 0xB2B7B4, 0x555B5B, 0x292D2D],
                         CGPoint(x: x, y: y), CGPoint(x: x + w, y: y))
                line(x + w * 0.28, y + 1, x + w * 0.28, y + h - 1, 0xE9E9DC, 0.5, 0.8)
            }
            // Ground and contact shadows. They belong to this cached body, never the animated lamp.
            context.drawLayer { shadow in
                shadow.addFilter(.blur(radius: 4))
                shadow.fill(rect(28, 315, 420, 14, 4), with: .color(.black.opacity(0.5)))
            }
            var board = Path()
            board.move(to: CGPoint(x: 49, y: 188)); board.addLine(to: CGPoint(x: 421, y: 188))
            board.addLine(to: CGPoint(x: 450, y: 310)); board.addLine(to: CGPoint(x: 20, y: 310)); board.closeSubpath()
            gradient(board, [0x39372B, 0x29291F], CGPoint(x: 49, y: 188), CGPoint(x: 360, y: 310))
            context.drawLayer { grain in
                grain.clip(to: board); grain.draw(wood, in: CGRect(x: 20, y: 188, width: 430, height: 122))
            }
            line(50, 188, 420, 188, 0xB7AB87, 0.5, 0.3)
            gradient(rect(20, 310, 430, 18, 2), [0x63533B, 0x30271E, 0x191A14], CGPoint(x: 20, y: 310), CGPoint(x: 20, y: 328))
            context.drawLayer { grain in
                grain.clip(to: rect(20, 312, 430, 16, 2)); grain.draw(wood, in: CGRect(x: 20, y: 312, width: 430, height: 16))
            }
            // A rubbed front-left corner exposes the laminate substrate, never a uniform outline.
            var wear = Path(); wear.move(to: CGPoint(x: 21, y: 312)); wear.addLine(to: CGPoint(x: 35, y: 311))
            wear.addLine(to: CGPoint(x: 30, y: 314)); wear.addLine(to: CGPoint(x: 21, y: 316)); wear.closeSubpath()
            solid(wear, 0xA38B60, 0.65)
            context.drawLayer { contact in
                contact.addFilter(.blur(radius: 2))
                contact.fill(rect(73, 307, 218, 10, 2), with: .color(.black.opacity(0.45)))
                contact.fill(rect(31, 306, 43, 7, 2), with: .color(.black.opacity(0.6)))
                contact.fill(rect(319, 312, 121, 6, 2), with: .color(.black.opacity(0.5)))
            }
            solid(rect(21, 310, 428, 2), 0x90775A, 0.65)
            line(27, 314, 442, 314, 0xAAA08A, 0.5, 0.25)
            for i in 0..<12 {
                let x = CGFloat(28 + i * 32)
                line(x, 325, x + 10, 325, 0xB79A6F, 0.6, 0.2)
            }
            // Black steel column with a chrome edge and a toothed rack.
            metal(43, 14, 17, 298, 2)
            solid(rect(55, 19, 4, 282), 0x141817)
            for i in 0..<43 {
                line(55, CGFloat(22 + i * 6), 59, CGFloat(22 + i * 6), 0x969D97, 0.8, 0.6)
            }
            metal(33, 299, 40, 11, 1)
            solid(rect(39, 302, 4, 3, 1), 0x151716)
            solid(rect(64, 302, 4, 3, 1), 0x151716)
            // Cast carriage, horizontal arm and the side handwheel.
            gradient(rect(38, 35, 31, 42, 2), [0x454847, 0x202423], CGPoint(x: 38, y: 35), CGPoint(x: 69, y: 77))
            metal(62, 40, 72, 12)
            solid(rect(67, 51, 64, 4), 0x111311, 0.8)
            gradient(Path(ellipseIn: CGRect(x: 24, y: 46, width: 22, height: 22)), [0x767972, 0x242927],
                     CGPoint(x: 24, y: 46), CGPoint(x: 46, y: 68))
            for i in 0..<12 {
                let a = Double(i) * .pi / 6
                line(35 + 8 * cos(a), 57 + 8 * sin(a), 35 + 10 * cos(a), 57 + 10 * sin(a), 0x171B19, 1)
            }
            // Power cable leaves the lamp house and hangs behind the column.
            var cable = Path(); cable.move(to: CGPoint(x: 129, y: 29))
            cable.addCurve(to: CGPoint(x: 65, y: 131), control1: CGPoint(x: 76, y: 3), control2: CGPoint(x: 83, y: 98))
            cable.addCurve(to: CGPoint(x: 27, y: 313), control1: CGPoint(x: 38, y: 190), control2: CGPoint(x: 82, y: 285))
            context.stroke(cable, with: .color(Color(hex: 0x111513)), style: StrokeStyle(lineWidth: 2.3, lineCap: .round))
            // Crinkle-painted lamp house: restrained bevel, sharp upper-left light, dark underside.
            let head = rect(118, 10, 124, 63, 5)
            gradient(head, [0x353A33, 0x252A24, 0x181D18], CGPoint(x: 118, y: 10), CGPoint(x: 238, y: 73))
            context.drawLayer { paint in
                paint.clip(to: head)
                paint.draw(tile, in: CGRect(x: 118, y: 10, width: 128, height: 128))
            }
            line(124, 11, 235, 11, 0xA7AA9B, 0.6, 0.7)
            line(119, 16, 119, 66, 0x8C9186, 0.5, 0.65)
            solid(rect(122, 67, 116, 6, 1), 0x121712, 0.8)
            for i in 0..<10 {
                solid(rect(CGFloat(131 + i * 9), 23, 4, 10, 1), 0x101510)
                line(CGFloat(132 + i * 9), 33, CGFloat(135 + i * 9), 33, 0x75796D, 0.5, 0.7)
            }
            solid(rect(213, 37, 15, 7, 1), 0x161610)
            solid(rect(215, 39, 11, 3, 1), 0x57231B)
            // Rear half of the steel carrier. Its front lip is above the moving film in the live stage.
            gradient(rect(107, 75, 147, 47, 1), [0x494F49, 0x1E241F], CGPoint(x: 107, y: 75), CGPoint(x: 254, y: 122))
            solid(rect(128, 83, 104, 28), 0x080D09)
            // Near-black leatherette: a narrow lit top face above a much darker under-fold.
            // The bottom flares slightly. Fixed, uneven return depths break the radiator's regular ribs.
            let depths: [CGFloat] = [1.25, 1.85, 1.4, 1.7, 1.2, 1.95, 1.5]
            for i in 0..<7 {
                let y = CGFloat(123 + i * 4), spread = CGFloat(i) * 0.35, depth = depths[i]
                let l = 148 - spread, r = 212 + spread, face = 0.65 + depth * 0.3
                var top = Path(); top.move(to: CGPoint(x: l, y: y))
                top.addLine(to: CGPoint(x: r, y: y)); top.addLine(to: CGPoint(x: r - depth, y: y + face))
                top.addLine(to: CGPoint(x: l + depth, y: y + face)); top.closeSubpath()
                gradient(top, [0x393D34, 0x171B16], CGPoint(x: l, y: y), CGPoint(x: r, y: y + face))
                var under = Path(); under.move(to: CGPoint(x: l + depth, y: y + face))
                under.addLine(to: CGPoint(x: r - depth, y: y + face)); under.addLine(to: CGPoint(x: r, y: y + 4))
                under.addLine(to: CGPoint(x: l, y: y + 4)); under.closeSubpath()
                gradient(under, [0x0B0E0A, 0x030503], CGPoint(x: l, y: y + face), CGPoint(x: r, y: y + 4))
                line(l + 0.8, y + 0.15, r - 1, y + 0.15, 0x7B8271, 0.3, 0.3)
                line(l, y + 0.3, l + depth, y + face, 0x525A48, 0.45, 0.45)
                line(r - depth, y + face, r, y + 4, 0x020402, 0.8)
            }
            context.drawLayer { contact in
                contact.addFilter(.blur(radius: 1.5))
                contact.fill(rect(158, 150, 46, 5, 1), with: .color(.black.opacity(0.65)))
            }
            // Lens barrel, knurled aperture ring and quiet engraved numerals.
            metal(159, 151, 42, 8)
            gradient(rect(157, 158, 46, 9, 1), [0x5E6259, 0x222820], CGPoint(x: 157, y: 158), CGPoint(x: 157, y: 167))
            for i in 0..<21 { line(CGFloat(159 + i * 2), 159, CGFloat(159 + i * 2), 165, 0x10170F, 0.7) }
            context.draw(Text("2.8   4   5.6   8").font(.system(size: 3.5, weight: .medium)).foregroundStyle(Color(hex: 0xD0CDBB)),
                         at: CGPoint(x: 180, y: 155))
            solid(rect(162, 167, 36, 4, 1), 0x171F17)
            line(167, 170, 193, 170, 0xA9ACA0, 0.5, 0.6)
            // Focus spindle, handwheel and small screws catch the same top-left key.
            metal(211, 131, 15, 4)
            gradient(Path(ellipseIn: CGRect(x: 221, y: 124, width: 16, height: 16)), [0x777A6C, 0x1B241A],
                     CGPoint(x: 221, y: 124), CGPoint(x: 237, y: 140))
            solid(Path(ellipseIn: CGRect(x: 225, y: 128, width: 8, height: 8)), 0x31392B)
            for point in [CGPoint(x: 126, y: 61), CGPoint(x: 234, y: 61), CGPoint(x: 46, y: 39)] {
                solid(Path(ellipseIn: CGRect(x: point.x, y: point.y, width: 3, height: 3)), 0x7A8071)
                line(point.x + 0.7, point.y + 1.5, point.x + 2.3, point.y + 1.5, 0x151C13, 0.5)
            }
            // Yellowed easel body and outer steel blade rails; the live sheet is layered on top.
            gradient(rect(72, 191, 216, 125, 2), [0xAFA88B, 0x6D705D], CGPoint(x: 72, y: 191), CGPoint(x: 288, y: 316))
            gradient(rect(72, 311, 216, 6, 1), [0x7F806D, 0x3D4337], CGPoint(x: 72, y: 311), CGPoint(x: 72, y: 317))
            line(73, 192, 286, 192, 0xE5DFC2, 0.6, 0.8)
            line(75, 313, 285, 313, 0xC5C3A8, 0.5, 0.5)
            metal(74, 193, 4, 120)
            metal(283, 193, 4, 120)
        }
        .frame(width: 460, height: 340)
        .drawingGroup()
    }
}
