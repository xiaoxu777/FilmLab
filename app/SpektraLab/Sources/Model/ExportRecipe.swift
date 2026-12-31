//  ExportRecipe.swift — what Export makes: format, size, colour, where it goes.
//
//  The desktop's recipes on a sheet (design/flow, E1): Format, Size, Colour,
//  Quality, and Save to Files or Share — and, since 2026-11-11, 1.x's naming
//  (issue #111): the file's name made of the original name, the film, the
//  paper and the date, in the order the chips are dragged into (`Naming`). No
//  Digital Intermediate.
//
//  **A recipe is saved under a name** (the owner, 2026-10-08: "an actual
//  create export recipe feature must exist"), as the desktop's are
//  (`Export/ExportRecipe.swift` there, the maintainer's): the ones the app
//  starts with, and whatever the user saves beside them (`ExportRecipeStore`).
//  Four containers and four colour spaces, every pair of them offered:
//  HEIF, JPEG, PNG and TIFF; sRGB, Adobe RGB, Display P3 and ProPhoto RGB.
//
//  **The format is the pair**, as on the desktop: a container and the bits it
//  writes. JPEG, HEIF and PNG are 8 bits a channel, TIFF is 16. A depth
//  control beside it would be a second way to say the same thing.
//
//  **Every size develops again from the original.** An export is never an
//  upscaled preview. A bordered export applies the size to the finished sheet.
//  When the original cannot be read (its disk is unplugged) the only size on
//  offer is the preview copy's, named as that (F4), with the file's name saying
//  so. A reduced render is never labelled full (AGENTS.md).

import CoreGraphics
import Foundation

struct ExportRecipe: Codable, Equatable, Hashable, Sendable, Identifiable {
    /// The keys as they are written: renaming a property must not move its key.
    enum CodingKeys: String, CodingKey {
        case id = "id", title = "title", format = "format", size = "size", colour = "colour", quality = "quality",
            destination = "destination", naming = "naming", frame = "frame"
    }
    enum Format: String, Codable, CaseIterable, Sendable {
        case jpeg = "JPEG", heif = "HEIF", png = "PNG", tiff = "TIFF"
        var fileExtension: String {
            switch self {
            case .jpeg: "jpg"
            case .heif: "heic"
            case .png: "png"
            case .tiff: "tif"
            }
        }
        /// TIFF is 16-bit; the other three are 8.
        var bitDepth: Int { self == .tiff ? 16 : 8 }
        /// JPEG and HEIF lose a little to be small, and say how much. PNG and
        /// TIFF keep every value they are handed.
        var takesQuality: Bool { self == .jpeg || self == .heif }
        /// "TIFF 16-bit": the format with its depth where the depth is not the
        /// usual eight.
        var title: String { self == .tiff ? L("TIFF 16-bit") : rawValue }
    }

    enum Size: Codable, Equatable, Hashable, Sendable {
        /// The keys as they are written: a case's name and its labels are keys, and must not move with a rename.
        enum CodingKeys: String, CodingKey {
            case full = "full", megapixels = "megapixels", longEdge = "longEdge", shortEdge = "shortEdge",
                preview = "preview"
        }
        enum MegapixelsCodingKeys: String, CodingKey { case _0 = "_0" }
        enum LongEdgeCodingKeys: String, CodingKey { case _0 = "_0" }
        enum ShortEdgeCodingKeys: String, CodingKey { case _0 = "_0" }
        /// The original's own size, up to the device's cap.
        case full
        /// A pixel count: 12 MP is the size Export offers beside Full (`twelveMegapixels`).
        case megapixels(Double)
        /// A long edge: 2048.
        case longEdge(Int)
        /// A short edge: 1080 (2026-10-20, the owner's custom size). Never larger than the original.
        case shortEdge(Int)
        /// The preview copy, when the original is away. Never called full.
        case preview

        var title: String {
            switch self {
            case .full: "Full"
            case .megapixels(let mp): "\(Int(mp)) MP"
            case .longEdge(let e): "\(e)"
            case .shortEdge(let e): "short \(e)"
            case .preview: "Preview"
            }
        }
        /// `title` as a page shows it. `title` itself is the log's word for the size, and stays English.
        var shownTitle: String { L(shown: title) }
    }

    /// The space the file's numbers are in, and the profile it carries.
    /// The picture is brought into it by the engine's own transform — its
    /// gamut compression, not a clip (`OutputTransform.swift`).
    enum Colour: String, Codable, CaseIterable, Sendable {
        case sRGB = "sRGB", adobeRGB = "Adobe RGB", displayP3 = "Display P3", proPhoto = "ProPhoto"
        /// The engine's name for the space (`spk_output_transform`'s `dst_cs`,
        /// `engine/src/core/colour.cpp`), which is also its name in full.
        var engineName: String {
            switch self {
            case .sRGB: "sRGB"
            case .adobeRGB: "Adobe RGB (1998)"
            case .displayP3: "Display P3"
            case .proPhoto: "ProPhoto RGB"
            }
        }
        /// As a menu names it: in full.
        var fullName: String { engineName }
    }

    /// How a file carries its HDR, where the frame has Enable HDR (RFC-046): the
    /// gain map written and the metadata beside it (`HDRContainer`). Nothing of it is written for a frame without.
    enum HDRLayout: String, Codable, CaseIterable, Sendable {
        /// An ISO 21496-1 map only (Gamma 1), a 10-bit HEIF's; no file is written in it this round
        /// (the HEIF here is 8-bit), kept so the container's rules stay whole.
        case iso
        /// Apple's camera's own: one map in Apple's coding, declared as Apple's (MakerApple headroom,
        /// XMP) and as ISO's with the fitted Gamma — and, in a JPEG, as Adobe's `hdrgm` too (D8, below).
        case appleCamera
    }

    enum Destination: String, Codable, CaseIterable, Sendable {
        case files = "Files", share = "Share"
        /// The raw value is what a kept recipe and the log say; this is the page's word for it.
        var shownTitle: String { L(shown: rawValue) }

        /// Words a 2.1 recipe may hold that name no destination now, and the one each is read as.
        /// "Photos" is the format's destination for the Photos library, which this app does not
        /// write to: 2.1 on the Mac never offered it and read it as Files, and so does this build.
        /// Written back as Files at the next save.
        static let retired: [String: Destination] = ["Photos": .files]

        /// A kept word, or a retired one (`retired`); anything else throws, and the recipe takes its
        /// default for the field (`ExportRecipe.init(from:)`).
        init(from decoder: Decoder) throws {
            let word = try decoder.singleValueContainer().decode(String.self)
            guard let d = Destination(rawValue: word) ?? Self.retired[word] else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                        debugDescription: "no destination \"\(word)\""))
            }
            self = d
        }
    }

    /// Width in whole percent of the finished picture's short edge. An explicit off value
    /// lets a batch keep its choice even if the controls change while later frames are rendering.
    struct FrameBorder: Codable, Hashable, Sendable {
        enum Colour: String, Codable, CaseIterable, Sendable { case white, black }
        var enabled = true
        var percent = 6
        var colour: Colour = .white
        /// 导出's FilmLab mark goes on the paper below the picture (`FilmLabCreditMarkSettings`): the bottom edge is
        /// widened as far as the mark needs (`ExportFrameLayout.make`), the other three keep `percent`. Nil in every
        /// border kept before 2026-12-20, and in one with the mark off or on the photograph.
        var markBand: Bool? = nil
        /// 导出's 相机信息 on the paper below the picture: its layout's raw value ("bar", "label", "gallery";
        /// `ExportCameraCaption.Layout`), the bottom edge widened for it as for the mark (`ExportCaptionMetrics.band`). Nil in
        /// every border kept before 2026-12-21, and with the caption off or on the photograph.
        var captionBand: String? = nil
        var fraction: Double { enabled ? Double(percent.clamped(to: 1...25)) / 100 : 0 }

        func inset(for picture: PixelSize) -> Int {
            enabled ? Int((Double(picture.shortEdge) * Double(percent.clamped(to: 1...25)) / 100).rounded()) : 0
        }

        func sheet(for picture: PixelSize) -> PixelSize {
            let margin = 2 * inset(for: picture)
            return PixelSize(width: picture.width + margin, height: picture.height + margin)
        }

        /// `footer`: the paper added under the picture for the FilmLab mark, of the picture's short edge (the file's
        /// `ExportFrameLayout.footer`, as `FilmLabCreditMarkInput.footer` hands it to the page); 0 for none.
        func aspect(around pictureAspect: Double, footer: Double = 0) -> Double {
            let short = min(pictureAspect, 1)
            let margin = 2 * fraction * short
            return (pictureAspect + margin) / (1 + margin + (enabled ? footer * short : 0))
        }

        func previewInset(in sheet: CGSize) -> CGFloat {
            let fraction = CGFloat(self.fraction)
            return min(sheet.width, sheet.height) * fraction / (1 + 2 * fraction)
        }

        /// The page's sheet of `sheet` points round a picture of `pictureAspect`: the inset on the top and the sides,
        /// and the paper added under the picture. With no footer the inset is `previewInset`'s.
        func previewEdges(in sheet: CGSize, pictureAspect: Double, footer: Double = 0) -> (inset: CGFloat, footer: CGFloat) {
            guard enabled, footer > 0 else { return (previewInset(in: sheet), 0) }
            let short = CGFloat(min(pictureAspect, 1))
            // In units of the picture's height: the sheet is a + 2i wide.
            let k = sheet.width / (CGFloat(pictureAspect) + 2 * CGFloat(fraction) * short)
            return (k * CGFloat(fraction) * short, k * CGFloat(footer) * short)
        }
    }

    var frame: FrameBorder? = nil
    var id = UUID()
    /// The name it was saved under. Nil is a recipe named for what it makes.
    var title: String? = nil
    var format: Format = .jpeg
    /// Full: the picture's own pixels (the owner, 2026-10-20: a 45 MP RAW went out at 12 MP
    /// because every recipe started there).
    var size: Size = .full
    var colour: Colour = .displayP3
    /// 1…100, for JPEG and HEIF.
    var quality = 95
    var destination: Destination = .files
    /// The file's name (issue #111). The original name alone unless chosen otherwise, so a recipe kept
    /// before 2026-11-11, which has none, names its files as it always did.
    var naming = Naming()

    /// "JPEG · Display P3", "TIFF 16-bit · ProPhoto": what a recipe makes, as
    /// its chip says it when it has no name of its own.
    var builtName: String { format.title + " · " + colour.rawValue }

    /// The recipe's chip, and Settings' Recipe row: the name it was saved
    /// under, or what it makes.
    var name: String { title ?? builtName }

    /// ProPhoto holds colours far outside what a screen shows, so its steps
    /// are wide: in 8 bits a smooth tone — a sky — can show them. Said under
    /// the Colour row, and never a reason to refuse the pair.
    /// The layout an HDR frame's file is written in (RFC-046; `PRD/HDR-PORT-PLAN-2026-11-06.md` D8): the
    /// camera's in every JPEG and HEIF — the desktop's are 8-bit, the only depth the camera's layout takes — in
    /// any colour space; a JPEG's also declares the same map as Adobe's `hdrgm` (`HDRUltraHDR`). D8 measured
    /// all of them HDR in ImageIO and in Adobe Camera Raw 18.6, the Apple coding within 0.05 stop of pure ISO.
    /// Decided by the file, never kept in a recipe. PNG and TIFF carry no map (`carriesGainMap`).
    var hdrLayoutInEffect: HDRLayout {
        format == .jpeg || format == .heif ? .appleCamera : .iso
    }

    var mayBand: Bool { colour == .proPhoto && format.bitDepth == 8 }

    /// Whether two recipes make the same file in the same place, whatever
    /// they are called.
    func sameSettings(as other: ExportRecipe) -> Bool {
        format == other.format && size == other.size && colour == other.colour && frame == other.frame
            && (!format.takesQuality || quality == other.quality) && destination == other.destination
            && naming.chosen == other.naming.chosen && naming.separator == other.naming.separator
    }

    /// The recipes the app starts with. Their ids are fixed, so a library that
    /// names one of them finds it in every build.
    ///
    /// JPEG · sRGB first (2026-10-20). A library that saved its recipes before it existed
    /// keeps its own list.
    static let builtIn: [ExportRecipe] = [
        ExportRecipe(id: UUID(uuidString: "5B1D0005-0000-4000-8000-53504B524543")!, format: .jpeg, colour: .sRGB),
        ExportRecipe(id: UUID(uuidString: "5B1D0001-0000-4000-8000-53504B524543")!, format: .jpeg, colour: .displayP3),
        ExportRecipe(id: UUID(uuidString: "5B1D0002-0000-4000-8000-53504B524543")!, format: .heif, colour: .displayP3),
        ExportRecipe(id: UUID(uuidString: "5B1D0003-0000-4000-8000-53504B524543")!, format: .tiff, colour: .proPhoto),
        ExportRecipe(id: UUID(uuidString: "5B1D0004-0000-4000-8000-53504B524543")!, format: .png, colour: .sRGB),
    ]

    /// What every recipe was made at until 2026-10-20, and what a library that never
    /// changed it still keeps: moved to Full once (`movedToFull`).
    static let formerDefaultSize = Size.megapixels(12)

    /// The pixel count Export offers beside Full: 12 MP.
    static let twelveMegapixels = 12.0

    /// The once-only move of a kept recipe off the former 12 MP default: the app's own
    /// recipes and the one Export opens with. A recipe the user saved under a name of
    /// their own keeps its size.
    static let movedToFullKey = "recipes.movedToFull.2026-10-20"

    /// The longest name a recipe is saved under: a chip holds about this much.
    static let longestTitle = 28

    /// A name as it is kept: trimmed, one line, no longer than a chip holds.
    /// Nil for a name with nothing in it.
    static func cleanTitle(_ raw: String) -> String? {
        let line = raw.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        return String(line.prefix(longestTitle)).trimmingCharacters(in: .whitespaces)
    }

    /// A name as the words a chip may show of it, in order, which joined are
    /// the name: each word with the space after it, and a mark that stands
    /// between two words with the word it leads — "TIFF 16-bit · ProPhoto" is
    /// "TIFF ", "16-bit ", "· ProPhoto". A name written without spaces
    /// (Chinese, Japanese) is broken where its language breaks its words.
    ///
    /// For the recipes' row (`RecipeChips`): a chip partly off the page shows
    /// the words of its name that are whole on the page, and no part of
    /// another. The drawings' rule is "never a cut word", and until 2026-10-12
    /// the row kept it by showing such a chip with no words at all — which a
    /// tester of the beta took for a recipe with no name ("recipe名字空了").
    static func words(of name: String) -> [String] {
        // By spaces, each piece keeping the spaces after it.
        var pieces: [String] = []
        var piece = ""
        for character in name {
            if character != " ", piece.last == " " {
                pieces.append(piece)
                piece = ""
            }
            piece.append(character)
        }
        if !piece.isEmpty { pieces.append(piece) }
        // A piece with no letter and no digit in it is a mark: it leads the word after it.
        var words: [String] = []
        var mark = ""
        for piece in pieces {
            guard piece.contains(where: { $0.isLetter || $0.isNumber }) else { mark += piece; continue }
            words += unspaced(mark + piece)
            mark = ""
        }
        if !mark.isEmpty {
            if words.isEmpty { words = [mark] } else { words[words.count - 1] += mark }
        }
        return words
    }

    /// A piece with no space in it, as its words where its script writes them
    /// without one; whole otherwise ("16-bit" is one word, whatever a
    /// dictionary makes of its hyphen).
    private static func unspaced(_ piece: String) -> [String] {
        let unspacedScripts: [ClosedRange<UInt32>] = [0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F]
        guard piece.unicodeScalars.contains(where: { scalar in unspacedScripts.contains { $0.contains(scalar.value) } }) else { return [piece] }
        var starts: [String.Index] = []
        piece.enumerateSubstrings(in: piece.startIndex..., options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            starts.append(range.lowerBound)
        }
        // From one word's first character to the next word's: what stands between two words stays with the first.
        guard starts.count > 1 else { return [piece] }
        starts[0] = piece.startIndex
        var words: [String] = []
        for i in starts.indices {
            let word = String(piece[starts[i]..<(i + 1 < starts.count ? starts[i + 1] : piece.endIndex)])
            // What the language's own breaking hands over with no letter in it — the space that ends
            // the piece — is no word: it stays with the one before.
            if word.contains(where: { $0.isLetter || $0.isNumber }) || words.isEmpty { words.append(word) } else { words[words.count - 1] += word }
        }
        return words
    }

    /// The pixels this recipe makes from a frame. `cap` is the device's develop
    /// cap in megapixels: a file larger than the device can develop is decoded
    /// smaller and labelled, never refused and never called full.
    func outputSize(original: PixelSize, preview: PixelSize, capMegapixels: Double) -> PixelSize {
        let capped = original.scaled(toMegapixels: capMegapixels)
        switch size {
        case .full: return capped
        case .megapixels(let mp): return capped.scaled(toMegapixels: mp)
        case .longEdge(let e): return capped.scaled(toLongEdge: e)
        case .shortEdge(let e): return capped.scaled(toShortEdge: e)
        case .preview: return preview
        }
    }

    /// "_DSC0061.jpg"; the preview size says so in its name: "R0000412_preview.jpg".
    func fileName(stem: String) -> String {
        (size == .preview ? stem + "_preview" : stem) + "." + format.fileExtension
    }

    /// The file's name for a frame, as the recipe's naming makes it: "_DSC0061_Portra_400_Portra_Endura.jpg".
    /// The preview size's mark goes after the parts.
    func fileName(_ context: Naming.Context) -> String { fileName(stem: naming.stem(context)) }
}

/// A platform's allowed aspect ratios and the colour of the paper outside the frame.
struct ExportPlatformPad: Equatable, Sendable {
    let fits: ClosedRange<Double>
    let colour: ExportRecipe.FrameBorder.Colour
}

/// The FilmLab mark's sizes that the border's layout needs too (`ExportCreditMark` draws it): one place for them.
enum ExportCreditMetrics {
    /// The code's modules a side: version 2 at level L holds `ExportCreditMark.address`, 28 bytes (its self-test checks
    /// it). Level M needs version 3, 29 modules; a crisp digital tile needs little of M's recovery, and WeChat's own
    /// reader (wechat_qrcode) read L and M alike at every size measured, so the fewer, larger modules win.
    static let modules = 25
    static let correction = "L"
    /// The white round the code, in modules: the standard's 4. 2.8.3 had 2, and WeChat's reader is strict about it.
    static let quiet = 4
    /// WeChat Moments re-encodes a post to about this long side before 识别图中二维码 reads it (the owner, 2026-12-20:
    /// "你这个二维码朋友圈不识别啊" — 2.8.3 sized the code at 5 % of the photograph's short side, 1.1-2 px a module there).
    static let wechatLongSide = 1080.0
    /// Pixels a module at that size, the least: the code is sized from the whole file's long side so a module is
    /// still this many pixels once WeChat has scaled the file down (and never fewer in a file smaller than that).
    /// 2: the owner posted marks at 1.4-3.1 px a module to Moments and every one scanned (2026-12-20); WeChat's own
    /// reader, re-encoded at 1080 (q70, q50) and 720, read every case from 2.2 and flickered below 2. The owner picked
    /// 2 ("A2") over 4, which they found far too big ("一定要这么大吗，这太夸张了").
    static let wechatModule = 2.0
    /// And never fewer than 3 pixels a module, in a file WeChat need not scale (1080 px or less; larger files get 3 or
    /// more from the rule anyway): at 2 the mark would fit, and cover, a thumbnail a couple of hundred pixels across.
    static let minimumModule = 3
    /// In from the photograph's edges, of its short side: the watermark's safe margin (`WatermarkGeometry.safeMargin`).
    static let margin = 0.04

    /// The words' ink height on a photograph (or picture) of short side `side`: where option 3 put them before the
    /// WeChat fix (38 % of a code 5 % of the short side, 29 modules of at least 3 px), so they no longer grow with the code.
    static func wordsInk(shortSide side: Double) -> Double {
        0.38 * Double(29 * max(3, Int((0.05 * side / 29).rounded())))
    }

    /// Pixels a module in a file whose long side is `long` pixels.
    static func module(fileLong long: Double) -> Int {
        max(minimumModule, Int((wechatModule * long / wechatLongSide - 1e-9).rounded(.up)))
    }

    /// The paper under the picture that holds the mark, in a file of long side `long`: the code's side with 0.3 of it
    /// above and below (more than the 4-module quiet zone the paper gives the code).
    static func band(fileLong long: Double) -> Int {
        let code = modules * module(fileLong: long)
        return code + 2 * Int((0.3 * Double(code)).rounded())
    }
}

/// 相机信息's sizes that the border's layout needs too (`ExportCameraCaption` draws it): shares of the finished picture's
/// √(width × height) in the file (of the photograph's on the photograph), so a portrait and a landscape of one size carry
/// the same words; the owner's second round of sheets (2026-12-21, "123 的方案都给到用户").
enum ExportCaptionMetrics {
    static func unit(_ width: Double, _ height: Double) -> Double { (width * height).squareRoot() }

    /// 1 一行: the line's font; the logo's height.
    static let lineText = 0.0145, lineLogo = 0.0153
    /// 2 居中: the logo's height; the line's font; the film's; the gaps under the logo and between the lines.
    static let centreLogo = 0.0178, centreText = 0.0137, centreSmall = 0.0120, centreGap = 0.0196, centreGap2 = 0.0122
    /// 3 画廊标签: the logo's height; the model's font; the two lines'; the gap between the rows.
    static let galleryLogo = 0.0137, galleryModel = 0.0137, galleryText = 0.0115, galleryGap = 0.0129
    /// 照片上: the logo's height; the model's font; the line's; the gap.
    static let photoLogo = 0.0150, photoModel = 0.0150, photoText = 0.0125, photoGap = 0.0110

    /// The paper under the picture a layout needs (file pixels), for a picture of `width` × `height` in the file: the
    /// sheets' (11, 17.6 and 14.3 % of the unit). One size per layout whatever a frame's file says, so every file of a
    /// batch has the same sheet.
    static func band(_ layout: String, width: Double, height: Double) -> Int {
        let share: Double
        switch layout {
        case "bar": share = 0.110
        case "label": share = 0.176
        case "gallery": share = 0.143
        default: return 0
        }
        return Int((share * unit(width, height)).rounded(.up))
    }
}

/// Integer placement on the full sheet, followed by one centred fit for both the base and gain map.
/// y down: `picture` is `frame`'s inset from its top and sides; a border with the FilmLab mark under it (`markBand`)
/// has `footer` more paper below.
struct ExportFrameLayout: Equatable, Sendable {
    let sheet: PixelSize
    let frame: CGRect
    let picture: CGRect
    let output: PixelSize
    /// Paper added under the picture for the FilmLab mark, sheet pixels; 0 for none.
    var footer = 0
    /// The border holds the FilmLab mark under the picture (`FrameBorder.markBand`).
    var markBand = false

    static func platformSheet(for picture: PixelSize, fits: ClosedRange<Double>) -> PixelSize? {
        let w = picture.width, h = picture.height
        guard w > 0, h > 0 else { return nil }
        let a = picture.aspect
        func margin(_ need: Int) -> Int { ((need + 1) / 2 + 15) / 16 * 16 }
        if a > fits.upperBound * 1.01 {
            return PixelSize(width: w, height: h + 2 * margin(Int((Double(w) / fits.upperBound).rounded(.up)) - h))
        }
        if a < fits.lowerBound / 1.01 {
            return PixelSize(width: w + 2 * margin(Int((Double(h) * fits.lowerBound).rounded(.up)) - w), height: h)
        }
        return nil
    }

    static func make(picture: PixelSize, frame border: ExportRecipe.FrameBorder?, platformPad: ExportPlatformPad?,
                     limit: ExportRecipe.Size) -> Self? {
        guard picture.width > 0, picture.height > 0 else { return nil }
        let caption = border?.captionBand.flatMap { ["bar", "label", "gallery"].contains($0) ? $0 : nil }
        guard let border, border.enabled, border.markBand == true || caption != nil else {
            return make(picture: picture, frame: border, platformPad: platformPad, limit: limit, footer: 0)
        }
        // The mark's band is sized in the file's pixels, and the file's size comes from the sheet the band widens (at
        // full size the file grows with it, and with the file the code): widen until the band holds what the file it
        // makes needs, never narrowing, then keep a pixel spare. 相机信息's bar or label needs its own height (of the
        // picture's size in the file); the band is the taller of the two.
        let inset = border.inset(for: picture)
        var footer = 0
        var made: Self?
        for _ in 0..<12 {
            guard let l = make(picture: picture, frame: border, platformPad: platformPad, limit: limit, footer: footer) else { return nil }
            made = l
            let scale = Double(l.scale)
            let qr = border.markBand == true ? Double(ExportCreditMetrics.band(fileLong: Double(max(l.output.width, l.output.height)))) : 0
            let words = caption.map { Double(ExportCaptionMetrics.band($0, width: Double(l.pictureOutput.width), height: Double(l.pictureOutput.height))) } ?? 0
            let need = max(qr, words)
            if Double(inset + footer) * scale >= need + 1 { break }
            footer = max(footer + 1, Int(((need + 1) / scale).rounded(.up)) - inset)
        }
        made?.markBand = true
        return made
    }

    private static func make(picture: PixelSize, frame border: ExportRecipe.FrameBorder?, platformPad: ExportPlatformPad?,
                             limit: ExportRecipe.Size, footer: Int) -> Self? {
        var framed = border?.sheet(for: picture) ?? picture
        framed.height += footer
        let sheet = platformPad.flatMap { platformSheet(for: framed, fits: $0.fits) } ?? framed
        guard sheet != picture else { return nil }
        let x = (sheet.width - framed.width) / 2, y = (sheet.height - framed.height) / 2
        let inset = (framed.width - picture.width) / 2
        var out = sheet
        switch limit {
        case .full, .preview: break
        case .longEdge(let edge): out = sheet.scaled(toLongEdge: edge)
        case .shortEdge(let edge): out = sheet.scaled(toShortEdge: edge)
        case .megapixels(let mp):
            if mp.isFinite, mp > 0, sheet.megapixels > mp {
                out = sheet.scaled(toMegapixels: mp)
                // Rounding both axes can put the sheet a partial row over budget.
                if out.width >= out.height {
                    out.width = min(out.width, Int(mp * 1_000_000 / Double(max(1, out.height))))
                } else {
                    out.height = min(out.height, Int(mp * 1_000_000 / Double(max(1, out.width))))
                }
            }
        }
        return Self(sheet: sheet, frame: CGRect(x: x, y: y, width: framed.width, height: framed.height),
                    picture: CGRect(x: x + inset, y: y + inset, width: picture.width, height: picture.height),
                    output: PixelSize(width: max(1, out.width), height: max(1, out.height)), footer: footer)
    }

    /// The sheet's pixels to the file's.
    var scale: CGFloat { min(CGFloat(output.width) / CGFloat(sheet.width), CGFloat(output.height) / CGFloat(sheet.height)) }

    var fitTransform: CGAffineTransform {
        let scale = self.scale
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                 tx: (CGFloat(output.width) - CGFloat(sheet.width) * scale) / 2,
                                 ty: (CGFloat(output.height) - CGFloat(sheet.height) * scale) / 2)
    }

    var pictureOutput: CGRect { picture.applying(fitTransform) }

    /// The paper under the picture, across the border, in the file (y down): where the FilmLab mark goes when the
    /// border holds it (`markBand`); nil otherwise.
    var bandOutput: CGRect? {
        guard markBand else { return nil }
        return CGRect(x: frame.minX, y: picture.maxY, width: frame.width, height: frame.maxY - picture.maxY).applying(fitTransform)
    }

    /// The footer as the page draws it: of the picture's short edge (`FrameBorder.aspect(around:footer:)`).
    var footerFraction: Double {
        footer > 0 ? Double(footer) / Double(max(1, min(picture.width, picture.height))) : 0
    }
}

// MARK: - naming

extension ExportRecipe {
    /// The file's name, as parts joined by a separator (issue #111; 1.x's `NamingRule`, `main_v1`'s
    /// `modern_UI/…/Export/ExportRecipe.swift` and `desktop/src/export/recipes.ts`).
    ///
    /// **Four parts, and only four**: the original name, the film, the paper, the date. Two lists, as 1.x
    /// kept them: `order` holds all four in the order the chips are drawn (dragged into shape), `tokens`
    /// the ones switched on, so the chips' order is the name's order and there is no third thing to keep
    /// in step. At least one is on: the setters make that so, not the view.
    ///
    /// Not a format string: the value of the control is the sample under it, which a list always makes.
    struct Naming: Codable, Hashable, Sendable {
        enum Token: String, Codable, CaseIterable, Identifiable, Sendable {
            case originalName, filmStock, printStock, date
            var id: String { rawValue }
            /// The chip's word.
            var title: String {
                switch self {
                case .originalName: L("Original Name")
                case .filmStock: L("Film")
                case .printStock: L("Paper")
                case .date: L("Date")
                }
            }
        }

        /// What a frame gives its name: its original name, and its film and paper as a name carries them
        /// (`token(_:)`), empty where there is none — a slide or a scanned negative has no paper.
        struct Context: Sendable {
            var originalName: String
            var filmStock: String
            var printStock: String
            var date: Date
            /// The frame's number among its image's variants (PRD-G §3), where the image has several: the second and
            /// later are named `<name>-2`, `-3` whatever parts are on, so two variants of one picture never take each
            /// other's name and a variant's file is named by its variant, not by which clashed first. Nil or 1: none.
            var variant: Int? = nil
        }

        /// Switched on, in `order`'s order. Never empty.
        private(set) var tokens: [Token] = [.originalName]
        /// All four, in the chips' order.
        private(set) var order: [Token] = Token.allCases
        var separator = "_"

        /// The separators offered: 1.x's underscore, a hyphen, a space.
        static let separators = ["_", "-", " "]

        init() {}

        /// 1.x's default: the original name, the film and the paper.
        static let withStocks: Naming = {
            var n = Naming()
            n.toggle(.filmStock)
            n.toggle(.printStock)
            return n
        }()

        var chosen: [Token] { order.filter { tokens.contains($0) } }
        func isOn(_ t: Token) -> Bool { tokens.contains(t) }

        /// A part on, or off — unless it is the last one on, which stays.
        mutating func toggle(_ t: Token) {
            if let i = tokens.firstIndex(of: t) {
                guard tokens.count > 1 else { return }
                tokens.remove(at: i)
            } else {
                tokens = order.filter { tokens.contains($0) || $0 == t }
            }
        }

        /// A chip dropped on another: it takes that one's place. Both lists move together.
        mutating func move(_ t: Token, before target: Token) {
            guard t != target, let from = order.firstIndex(of: t), let to = order.firstIndex(of: target) else { return }
            order.remove(at: from)
            order.insert(t, at: from < to ? to - 1 : to)
            tokens = order.filter { tokens.contains($0) }
        }

        /// A chip moved one place earlier or later (the chip's own menu: a drag is not the only way).
        mutating func shift(_ t: Token, by step: Int) {
            guard let from = order.firstIndex(of: t) else { return }
            let to = from + step
            guard order.indices.contains(to) else { return }
            order.swapAt(from, to)
            tokens = order.filter { tokens.contains($0) }
        }

        /// The name with no extension: the parts on, joined. Parts with nothing in them are left out, and
        /// a name with nothing in it is the original's — an empty name would write one file over and over.
        /// No path separator survives a stock's name: `/`, `\` and `:` become `-`.
        func stem(_ c: Context) -> String {
            let parts = chosen.compactMap { t -> String? in
                let s = switch t {
                case .originalName: c.originalName
                case .filmStock: c.filmStock
                case .printStock: c.printStock
                case .date: Self.dateFormatter.string(from: c.date)
                }
                return s.isEmpty ? nil : s
            }
            let joined = parts.joined(separator: separator)
            var name = joined.isEmpty ? c.originalName : joined
            // Not a part of its own, a chip that could be off (issue #111's four): a variant beyond the first always
            // says which it is.
            if let v = c.variant, v > 1 { name += "-\(v)" }
            return name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-")
                .replacingOccurrences(of: ":", with: "-")
        }

        /// A stock's name as a file's name carries it: no maker in front, spaces as underscores —
        /// "Kodak Portra 400" is "Portra_400" (1.x's `stockToken`).
        static func token(_ name: String) -> String {
            name.replacingOccurrences(of: #"^(Kodak|Fujifilm|Fuji|Ilford)\s+(Professional\s+)?"#, with: "", options: .regularExpression)
                .split(whereSeparator: \.isWhitespace).joined(separator: "_")
        }

        /// The date as a name carries it: 2026-11-11 (the issue's; it sorts).
        static let dateFormatter: DateFormatter = {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            f.locale = Locale(identifier: "en_US_POSIX")
            return f
        }()

        // Read leniently, as 1.x did: a part this build does not know is dropped, one the file does not
        // name keeps its place at the end, and nothing on is the original name.
        private enum CodingKeys: String, CodingKey { case tokens, order, separator }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            separator = ((try? c.decode(String.self, forKey: .separator)) ?? "_").filter { !"/\\:".contains($0) }
            let known = ((try? c.decode([String].self, forKey: .order)) ?? []).compactMap(Token.init(rawValue:))
            var unique: [Token] = []
            for t in known where !unique.contains(t) { unique.append(t) }
            order = unique + Token.allCases.filter { !unique.contains($0) }
            var on = ((try? c.decode([String].self, forKey: .tokens)) ?? []).compactMap(Token.init(rawValue:))
            if on.isEmpty { on = [.originalName] }
            tokens = order.filter { on.contains($0) }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(order, forKey: .order)
            try c.encode(tokens, forKey: .tokens)
            try c.encode(separator, forKey: .separator)
        }
    }
}

extension ExportRecipe {
    /// Read leniently, as the desktop reads its recipes: a file written by an
    /// earlier build has none of the fields added since, and one a person has
    /// edited may have a value this build does not know. Either keeps what it
    /// does say and takes the default for the rest — a decode that threw over
    /// one key would put the built-in recipes in place of the user's own.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
        title = (try? c.decode(String.self, forKey: .title)).flatMap(Self.cleanTitle)
        format = (try? c.decode(Format.self, forKey: .format)) ?? format
        size = (try? c.decode(Size.self, forKey: .size)) ?? size
        colour = (try? c.decode(Colour.self, forKey: .colour)) ?? colour
        quality = ((try? c.decode(Int.self, forKey: .quality)) ?? quality).clamped(to: 1...100)
        destination = (try? c.decode(Destination.self, forKey: .destination)) ?? destination
        frame = try? c.decodeIfPresent(FrameBorder.self, forKey: .frame)
        naming = (try? c.decode(Naming.self, forKey: .naming)) ?? naming
    }

    /// Written as read: every field, and the naming only where it is not the original name alone — so a
    /// recipe nobody gave a naming is the file it was before naming came back (`persisted_check`, 2.1.4's
    /// recipes written back the same), and a build before it reads one that has it, leaving the key.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(frame, forKey: .frame)
        try c.encode(id, forKey: .id)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encode(format, forKey: .format)
        try c.encode(size, forKey: .size)
        try c.encode(colour, forKey: .colour)
        try c.encode(quality, forKey: .quality)
        try c.encode(destination, forKey: .destination)
        if naming != Naming() { try c.encode(naming, forKey: .naming) }
    }
}
