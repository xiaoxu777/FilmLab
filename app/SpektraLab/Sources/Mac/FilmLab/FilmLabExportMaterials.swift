// Two temperatures: amber safelight, cool exposure. White belongs only to a finished print's margin.
import SwiftUI
import CoreGraphics

// The same 128 px tile serves the room, sheet and folder. Lazy once, never random work on a frame tick.
enum FilmLabExportMaterials {
    static let lamp = [Color(hex: 0x303033), Color(hex: 0x151518)]
    static let slot = Color(hex: 0xE8A33D)
    static let light = Color(hex: 0xF3F1EA)
    static let paper = [Color(hex: 0x2E2823), Color(hex: 0x3A322A)]
    static let printWhite = [Color(hex: 0xF3F1EA), Color(hex: 0xDEDAD1)]
    static let pale = Color(hex: 0xD5AE81)
    static let negativeBase = Color(hex: 0x3A2616)
    static let folderBack = [Color(hex: 0xC27A2A), Color(hex: 0x9C5A1E)]
    static let folderFront = [Color(hex: 0xF0B14C), Color(hex: 0xE8A33D), Color(hex: 0xD48A2C)]

    static let noise: CGImage? = {
        var seed: UInt64 = 0xD4A6_8001
        let bytes: [UInt8] = (0..<(128 * 128)).map { _ in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return UInt8(truncatingIfNeeded: seed >> 32)
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: 128, height: 128, bitsPerComponent: 8, bitsPerPixel: 8,
                       bytesPerRow: 128, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }()
}

struct FilmLabExportGrain: View {
    @Environment(\.displayScale) private var displayScale
    var opacity: Double
    var blend: BlendMode = .softLight
    var body: some View {
        if let noise = FilmLabExportMaterials.noise {
            Image(decorative: noise, scale: max(displayScale, 1), orientation: .up)
                .resizable(resizingMode: .tile).interpolation(.none)
                .blendMode(blend).opacity(opacity)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
