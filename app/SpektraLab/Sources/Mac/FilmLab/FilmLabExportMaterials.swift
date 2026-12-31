// Fixed reflectances under the room's safelight.
import SwiftUI

enum FilmLabExportMaterials {
    static let amber = Color(hex: 0xE8A33D)
    static let lamp = [Color(hex: 0x303033), Color(hex: 0x151518)]
    /// The enlarger's light in the air and at its slit: the safelight's amber, a little paler.
    static let lampLight = Color(hex: 0xF2B866)
    /// The same light on the sheet, as a dodge (under the lamp, half way, the far corners): the print up to a quarter
    /// brighter and a touch warmer, its blacks left alone.
    static let sheetLight = [Color(hex: 0x3A3324), Color(hex: 0x231F16), Color(hex: 0x0D0B08)]
    static let stockRGB = (r: CGFloat(0.70), g: CGFloat(0.665), b: CGFloat(0.60))
    static let stock = Color(.sRGB, red: Double(stockRGB.r), green: Double(stockRGB.g), blue: Double(stockRGB.b))
    static let edge = Color(hex: 0xA39986)
    static let pocket = Color(hex: 0x4E311E)
    static let folderBack = [Color(hex: 0xC27A2A), Color(hex: 0x9C5A1E)]
    static let folderFront = [Color(hex: 0xF0B14C), Color(hex: 0xE8A33D), Color(hex: 0xD48A2C)]
}
