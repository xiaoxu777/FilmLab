//  ExportCreditMarkSection.swift — 导出's FilmLab 水印: the switch, its three styles, where it goes, and the mark as the
//  page shows it.
//
//  The owner, 2026-12-20: "我想导出照片的时候，可以添加一个比方说，使用 filmlab 制作之类的水印，附上一个二维码导航到 filmlab 的
//  介绍页面（包括下载）"; of the redrawn sheet: "A 和 B 我都要 … 二维码和字通大 … 可以让这个字加到延展的白边上 … 再加一个纯图标的".
//  A choice of the export, not of the photograph: it sits in 导出's column under 四周加边, both editions, and is kept like
//  that border (`FilmLabFrameBorderSettings`): one setting for every purpose and preset, off until it is turned on. A
//  batch takes it when it starts (`ExportService.start`, and the border's `markBand` with the border's capture), so a
//  switch moved while pictures are still being written is the next batch's.
//
//  What it draws and where is `ExportCreditMark` (Engine). The page draws the very image the file gets, at the place
//  worked out from the file's own pixel size (`FilmLabCreditMarkOverlay`): on 导出's canvas (`DevelopCanvas`), in
//  预览效果's phone (`FilmLabPurposeShot`) and in the Export page's viewer, with the border's widened bottom edge
//  where the mark goes on the paper, so what is seen before 导出 is what is written (trap 33).

import SwiftUI

/// The one choice, for every purpose and preset. A check copy is another app (its own defaults), and a check's launch
/// can set it from its arguments (`-filmlab.export.creditMark.enabled YES -filmlab.export.creditMark.style icon`).
@MainActor
@Observable
final class FilmLabCreditMarkSettings {
    static let shared = FilmLabCreditMarkSettings()
    static let enabledKey = "filmlab.export.creditMark.enabled"
    static let styleKey = "filmlab.export.creditMark.style"
    static let placementKey = "filmlab.export.creditMark.placement"

    @ObservationIgnored private let defaults: UserDefaults
    var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Self.enabledKey) }
    }
    var style: ExportCreditMark.Style {
        didSet { defaults.set(style.rawValue, forKey: Self.styleKey) }
    }
    var placement: ExportCreditMark.Placement {
        didSet { defaults.set(placement.rawValue, forKey: Self.placementKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: Self.enabledKey)
        style = ExportCreditMark.Style(kept: defaults.string(forKey: Self.styleKey))
        placement = defaults.string(forKey: Self.placementKey).flatMap(ExportCreditMark.Placement.init(rawValue:)) ?? .photo
    }

    /// What a batch starting now carries; nil while it is off. The words are the app's language's now.
    var current: ExportCreditMark.Mark? {
        guard enabled else { return nil }
        return ExportCreditMark.Mark(style: style, words: L("Made with FilmLab"), language: Language.shared.current.rawValue,
                                     placement: placement)
    }

    /// The border is to hold the mark under the picture (`FrameBorder.markBand`, taken with the border's capture).
    var reservesBand: Bool { enabled && placement == .border }

    // MARK: the page's plate

    private struct Key: Equatable {
        var frame: LibraryFrame.ID
        var edit: FrameEdit
        var source: PixelSize
        var available: Bool
        var recipe: ExportRecipe
        var fits: ClosedRange<Double>?
        var padBlack: Bool
        var cropIsFrame: Bool
    }
    /// A few frames' answers, newest last: 预览效果's grid asks for up to nine posts at once.
    @ObservationIgnored private var made: [(key: Key, input: FilmLabCreditMarkInput?)] = []

    /// The plate as the page draws it over `frame`'s picture under `edit`, for a file made by `recipe` (and a purpose's
    /// `platformPad`): the batch's mark with the frame's photograph box, and the finished picture's pixels in that file.
    /// Nil while the mark is off.
    /// `batch`: a running batch's own mark (`ExportService.Batch.creditMark`, nil where it has none) for a page that shows
    /// a frame of that batch, as the Export page shows the running batch's border; omitted, the setting's.
    func overlay(_ frame: LibraryFrame, edit: FrameEdit, recipe: ExportRecipe, platformPad: ExportPlatformPad?,
                 model: AppServices, batch: ExportCreditMark.Mark?? = .none,
                 captionBatch: FilmLabCameraCaptionSettings.Setting?? = .none) -> FilmLabCreditMarkInput? {
        let chosen: ExportCreditMark.Mark?
        switch batch {
        case .some(let captured): chosen = captured
        case .none: chosen = current
        }
        // 相机信息 is laid out with the mark (`ExportCameraCaption.arrange`): either one on is a plate to draw.
        let captionSetting: FilmLabCameraCaptionSettings.Setting?
        switch captionBatch {
        case .some(let captured): captionSetting = captured
        case .none: captionSetting = FilmLabCameraCaptionSettings.shared.current
        }
        var caption = captionSetting.flatMap { FilmLabCameraCaptionSettings.caption(for: frame, edit: edit, setting: $0) }
        guard chosen != nil || caption != nil else { return nil }
        var mark = chosen
        let recipe = FilmLabFrameBorderSettings.shared.capture(recipe)
        let key = Key(frame: frame.id, edit: edit, source: frame.originalSize, available: frame.original.isAvailable, recipe: recipe,
                      fits: platformPad?.fits, padBlack: platformPad?.colour == .black, cropIsFrame: model.settings.cropRemapsFrame)
        let input: FilmLabCreditMarkInput?
        if let kept = made.last(where: { $0.key == key }) {
            input = kept.input
        } else {
            var f = frame
            f.edit = edit
            input = FilmLabExportSizeEstimate.fileGeometry(f, recipe: recipe, platformPad: platformPad, model: model)
                .map { g in
                    FilmLabCreditMarkInput(mark: nil, pixels: g.picture, box: model.creditMarkBox(f, edit: edit), band: g.band,
                                           footer: g.footer, paper: recipe.frame?.colour == .black ? .light : .dark, fileLong: g.fileLong)
                }
            made.append((key, input))
            if made.count > 32 { made.removeFirst(made.count - 32) }
        }
        guard var input else { return nil }
        // The words, style and place are the setting's now, whatever was kept for the frame; the tone the frame's picture's.
        if var m = mark {
            m.box = input.box
            if case .some(let captured?) = batch, captured.tone != nil { m.tone = captured.tone }
            else { m.tone = model.creditMarkTone(frame, edit: edit, mark: m, pixels: input.pixels, fileLong: input.fileLong) }
            mark = m
        }
        if var c = caption {
            c.box = input.box
            c.tone = model.cameraCaptionTone(frame, edit: edit, caption: c, mark: mark, pixels: input.pixels, band: input.band,
                                             fileLong: input.fileLong)
            caption = c
        }
        input.mark = mark
        input.caption = caption
        return input
    }
}

/// What the page needs to draw the file's mark over a picture.
struct FilmLabCreditMarkInput: Equatable {
    /// The FilmLab mark; nil while it is off (相机信息 alone).
    var mark: ExportCreditMark.Mark?
    /// 相机信息's words for the frame; nil while it is off or the frame says nothing.
    var caption: ExportCameraCaption.Caption? = nil
    /// The finished picture's pixels in the file (inside a border's sheet).
    var pixels: CGSize
    /// The photograph's box on it, unit, y down.
    var box: CGRect
    /// The paper under the picture that holds the mark, in the file's pixels from the picture's top left; nil where
    /// the mark is on the photograph.
    var band: CGRect? = nil
    /// The border's widened bottom edge, of the picture's short edge (`FrameBorder.aspect(around:footer:)`); 0 for none.
    var footer: Double = 0
    /// The ink the border's paper takes.
    var paper: ExportCreditMark.Tone = .dark
    /// The whole file's long side in pixels, which sizes the code (`ExportCreditMetrics.module`).
    var fileLong: Double = 0
}

extension ExportCreditMark.Style {
    var title: String {
        switch self {
        case .signature: L("Signature")
        case .edgePrint: L("Film Edge Print")
        case .icon: L("Icon Only")
        }
    }
}

extension ExportCreditMark.Placement {
    var title: String {
        switch self {
        case .photo: L("On the Photo")
        case .border: L("On the Border")
        }
    }
}

/// The FilmLab mark over a picture as the page shows it: the file's own image (`ExportCreditMark.plate`), at the
/// place the file gets (`ExportCreditMark.place`), scaled from the file's pixels to the points the picture is drawn at.
/// Laid over the picture's frame; on the paper it reaches below it, into the border's widened bottom edge.
struct FilmLabCreditMarkOverlay: View {
    let input: FilmLabCreditMarkInput

    var body: some View {
        GeometryReader { geo in
            let pixels = input.pixels
            if pixels.width > 0, geo.size.width > 0 {
                let laid = ExportCameraCaption.arrange(mark: input.mark, caption: input.caption,
                                                       picture: CGRect(origin: .zero, size: pixels), band: input.band,
                                                       fileLong: input.fileLong,
                                                       markTone: input.band != nil && input.mark?.placement == .border ? input.paper : nil,
                                                       captionTone: input.band != nil && input.caption?.layout.onPaper == true ? input.paper : nil)
                let k = geo.size.width / pixels.width
                let plates: [(CGImage, CGRect)] = [
                    laid.mark.flatMap { p in ExportCreditMark.plate(p.plan).map { ($0, p.plateRect) } },
                    laid.caption.flatMap { p in ExportCameraCaption.plate(p.plan).map { ($0, p.plateRect) } },
                ].compactMap { $0 }
                ForEach(plates.indices, id: \.self) { i in
                    let (plate, r) = plates[i]
                    Image(decorative: plate, scale: 1)
                        .resizable()
                        .interpolation(.medium)
                        .frame(width: r.width * k, height: r.height * k)
                        .position(x: r.midX * k, y: r.midY * k)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// What 导出's FilmLab 水印 and 相机信息 made in the turn of their first press, made beforehand off the main thread: the
/// QR code's modules (Core Image's generator and a context of its own, once a launch: `ExportCreditMark.code`), the
/// faces the plates are set in, the camera logos' documents, and each photograph's facts (its file's header:
/// `ExportCameraCaption.Facts.read`). The first switch-on of a launch held the main thread 125-155 ms for the mark and
/// 52 for 相机信息 where every later one takes 19-27 (FilmLab, 2026-12-26, Release on an M1 Max; 2.8.3 the same for
/// the mark). Nothing is drawn differently: the same functions the page calls, called once before it does, their
/// results kept where they always were (a `static let`, the plates' caches, `Facts`' table).
enum FilmLabExportWarm {
    private static let queue = DispatchQueue(label: "com.filmlab.export.warm", qos: .utility)
    private static let lock = NSLock()
    nonisolated(unsafe) private static var plates = false
    nonisolated(unsafe) private static var read: Set<URL> = []
    /// Times a warm-up was run, for a check to read.
    nonisolated(unsafe) static var runs = 0

    /// `sources`: the photographs 导出 shows (their files' headers are read once each); the plates' part runs once a launch.
    @MainActor static func run(sources: [URL]) {
        let words = L("Made with FilmLab"), language = Language.shared.current.rawValue
        lock.lock()
        let first = !plates
        plates = true
        let fresh = sources.filter { read.insert($0).inserted }
        lock.unlock()
        guard first || !fresh.isEmpty else { return }
        queue.async {
            let picture = CGRect(x: 0, y: 0, width: 6000, height: 4000)
            if first {
                _ = ExportCreditMark.code
                for style in ExportCreditMark.Style.allCases {
                    let mark = ExportCreditMark.Mark(style: style, words: words, language: language, placement: .photo)
                    if let placed = ExportCreditMark.place(mark, picture: picture, fileLong: 6000) { _ = ExportCreditMark.plate(placed.plan) }
                }
            }
            for url in fresh {
                let facts = ExportCameraCaption.Facts.read(url)
                guard let caption = ExportCameraCaption.caption(facts, items: ExportCameraCaption.Items(), film: "Kodak Portra 400",
                                                                layout: .photo, language: language) else { continue }
                let laid = ExportCameraCaption.arrange(mark: nil, caption: caption, picture: picture, band: nil, fileLong: 6000)
                if let placed = laid.caption { _ = ExportCameraCaption.plate(placed.plan) }
            }
            lock.lock(); runs += 1; lock.unlock()
        }
    }
}

struct FilmLabCreditMarkSection: View {
    @KeptSetting("filmlab.export.fold.creditMark") private var folded = true
    @Environment(\.accessibilityReduceMotion) private var reduce
    private var settings: FilmLabCreditMarkSettings { .shared }

    var body: some View {
        @Bindable var settings = settings
        let on = settings.enabled
        VStack(alignment: .leading, spacing: 0) {
            FilmLabSectionHeader(title: L("FilmLab Watermark"), folded: folded, id: "export.creditMark",
                                 value: folded ? (on ? settings.style.title : L("Off")) : nil,
                                 toggleFold: { folded.toggle() }) {
                FilmLabExportSwitch(label: L("FilmLab Watermark"), isOn: Binding(get: { on }, set: { value in
                    settings.enabled = value
                    if value { folded = false }
                }))
                    .accessibilityIdentifier("filmlab.export.creditMark")
            }
            FilmLabFold(open: !folded) {
                VStack(alignment: .leading, spacing: 8) {
                    // One short line (the owner, 2026-12-26: 「注释太啰嗦了」): where it goes is the choice below.
                    Text(L("A FilmLab mark with a QR code to the download page."))
                        .font(Theme.Font.ui(11.5)).foregroundStyle(Theme.dim)
                        .lineLimit(1).minimumScaleFactor(0.85)
                    if on {
                        // Each choice under its name (`FilmLabExportChoiceLabel`).
                        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                            GridRow {
                                FilmLabExportChoiceLabel(L("Style"))
                                SegmentedSwitch(options: ExportCreditMark.Style.allCases, selection: $settings.style,
                                                title: { $0.title }, height: 30, track: Theme.card)
                                    .accessibilityIdentifier("filmlab.export.creditMark.style")
                            }
                            GridRow {
                                FilmLabExportChoiceLabel(L("Place"))
                                SegmentedSwitch(options: ExportCreditMark.Placement.allCases, selection: $settings.placement,
                                                title: { $0.title }, height: 30, track: Theme.card)
                                    .accessibilityIdentifier("filmlab.export.creditMark.placement")
                            }
                        }
                        // Under the choice it is about, with the border one click away (`FilmLabBorderNeeded`).
                        if settings.placement == .border, !FilmLabFrameBorderSettings.shared.current.enabled {
                            FilmLabBorderNeeded()
                        }
                    }
                }
                .font(Theme.Font.ui(13, .medium))
                .padding(.horizontal, 16).padding(.bottom, 16)
            }
        }
        .filmLabFoldAnimation(value: folded)
        .animation(reduce || FilmLabExportPreviewMotion.calmCheck ? FilmLabExportPreviewMotion.crossfade : FilmLabExportPreviewMotion.near,
                   value: on)
    }
}
