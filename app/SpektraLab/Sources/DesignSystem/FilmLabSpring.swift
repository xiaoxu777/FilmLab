// Shared control motion. Damping keeps the step overshoot below 6% (press: 5.4%, select: 3.2%, slide: 1.5%).
import SwiftUI

enum FilmLabSpring {
    static let calmCheck = CommandLine.arguments.contains("--filmlab-reduce-motion")
    static let still = CommandLine.arguments.contains("--filmlab-mode-still")
    static let slow: Double = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--filmlab-mode-slow"), i + 1 < args.count,
              let n = Double(args[i + 1]), n.isFinite else { return 1 }
        return max(n, 0.1)
    }()

    static func reduced(_ system: Bool) -> Bool { system || calmCheck }
    static func fade(reduce: Bool = false) -> Animation? {
        still ? nil : .easeOut(duration: reduced(reduce) ? 0.15 : 0.30 * slow)
    }
    static func press(reduce: Bool) -> Animation? {
        still ? nil : reduced(reduce) ? .easeOut(duration: 0.15) : .spring(response: 0.24, dampingFraction: 0.68)
    }
    static func select(reduce: Bool) -> Animation? {
        still ? nil : reduced(reduce) ? .easeOut(duration: 0.15) : .spring(response: 0.34, dampingFraction: 0.74)
    }
    static func slide(reduce: Bool) -> Animation? {
        still ? nil : reduced(reduce) ? .easeOut(duration: 0.15) : .spring(response: 0.46 * slow, dampingFraction: 0.80)
    }
    /// Conservative 0.1% settling envelope, also used by delayed-mount classification (not a frame timer).
    static var settlingTime: Double { 0.75 * slow }
}
