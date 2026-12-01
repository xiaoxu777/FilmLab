// Capture the mounted card's face once at confirmation. A single
// bitmap supplies both the feeding sheet and every strip, including the type on the card.
import SwiftUI
import UIKit

enum FilmLabShredder {
    enum Card: Hashable { case grid(UUID), featured(UUID) }
    struct Shot {
        let image: UIImage
        let frame: CGRect
    }
    struct Face {
        let bounds: Anchor<CGRect>
        let render: @MainActor (CGSize) -> UIImage?
    }
    struct Faces: PreferenceKey {
        static let defaultValue: [Card: Face] = [:]
        static func reduce(value: inout [Card: Face], nextValue: () -> [Card: Face]) {
            value.merge(nextValue()) { _, new in new }
        }
    }

    struct Flight {
        let shot: Shot
        let began = Date()
        let slow: Double
        let reduce: Bool
        var duration: Double { (reduce ? 0.2 : 1.12) * slow }
    }

    struct Overlay: View {
        let flight: Flight
        var body: some View {
            TimelineView(.animation(minimumInterval: 1 / 60)) { timeline in
                // The canvas must read the timeline's date, or SwiftUI sees unchanged inputs and never redraws it.
                let now = timeline.date
                Canvas { context, _ in
                    let t = max(0, now.timeIntervalSince(flight.began)) / flight.slow
                    let box = flight.shot.frame
                    let picture = context.resolve(Image(uiImage: flight.shot.image))
                    if flight.reduce {
                        context.opacity = 1 - smooth(t / 0.2)
                        context.draw(picture, in: box)
                        return
                    }
                    let slot = box.maxY + 4
                    let fed = smooth(t / 0.55)
                    let paper = box.offsetBy(dx: 0, dy: fed * (box.height + 4))
                    var top = context
                    top.clip(to: Path(CGRect(x: box.minX, y: box.minY, width: box.width, height: slot - box.minY)))
                    top.draw(picture, in: paper)

                    let width = box.width / 14
                    for i in 0..<14 {
                        let fall = clamp((t - 0.55 - Double(i) * 0.005) / 0.45)
                        let spread = (Double(i) - 6.5) * (0.35 * fed + 1.5 * fall)
                        let travel = 48 * fall * fall
                        // What has gone through the slot comes out below at its own size, in strips.
                        let out = paper.offsetBy(dx: spread, dy: travel)
                        let strip = CGRect(x: out.minX + Double(i) * width, y: max(slot, out.minY),
                                          width: width - 1.2, height: max(0, out.maxY - max(slot, out.minY)))
                        var clipped = context
                        clipped.opacity = 1 - smooth(fall)
                        clipped.clip(to: Path(strip))
                        clipped.draw(picture, in: out)
                    }
                    let opening = CGRect(x: box.minX - 3, y: slot - 2, width: box.width + 6, height: 5)
                    context.opacity = smooth(t / 0.09) * (1 - smooth((t - 0.99) / 0.13))
                    let lip = Path(roundedRect: opening, cornerRadius: 2.5)
                    context.fill(lip, with: .color(Color(white: 0.055)))
                    context.stroke(lip, with: .color(Color(white: 0.3)), lineWidth: 0.7)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }

        private func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
        private func smooth(_ x: Double) -> Double { let u = clamp(x); return u * u * (3 - 2 * u) }
    }
}

// Apply inside the card body, after the loaded UIImage and text have become view values.
// Rendering that face also includes the part outside the scroll viewport, without a second load.
extension View {
    @MainActor func filmLabShredderCard(_ card: FilmLabShredder.Card) -> some View {
        anchorPreference(key: FilmLabShredder.Faces.self, value: .bounds) { bounds in
            [card: .init(bounds: bounds) { size in
                let renderer = ImageRenderer(content: self.frame(width: size.width, height: size.height)
                    .environment(\.colorScheme, .dark))
                renderer.scale = UIScreen.main.scale
                return renderer.uiImage
            }]
        }
    }
}
