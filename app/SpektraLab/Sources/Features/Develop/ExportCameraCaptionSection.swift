//  ExportCameraCaptionSection.swift — 导出's 相机信息: the switch, its four layouts, what it says, and each frame's words.
//
//  The owner, 2026-12-21: "我还希望分享卡片还可以加相机参数和品牌还有 logo 这样的，还有用的哪一款胶片的"; of the
//  second round's three sheets: "123 的方案都给到用户". A choice of the export like the FilmLab mark (`FilmLabCreditMarkSettings`): one setting for every
//  purpose and preset, off until it is turned on, in 导出's column under the mark, both editions. A batch takes it when it
//  starts (`ExportService.start`; the border's `captionBand` with the border's capture), and each frame's order carries
//  its words (`ExportService` makes them here, `caption(for:)`).
//
//  What it draws and where is `ExportCameraCaption` (Engine). The page draws the very image the file gets beside the
//  mark (`FilmLabCreditMarkOverlay`, which lays both out with `ExportCameraCaption.arrange`), so what is seen is written.

import SwiftUI

@MainActor
@Observable
final class FilmLabCameraCaptionSettings {
    static let shared = FilmLabCameraCaptionSettings()
    static let enabledKey = "filmlab.export.cameraCaption.enabled"
    static let layoutKey = "filmlab.export.cameraCaption.layout"
    static let itemsKey = "filmlab.export.cameraCaption.items"

    @ObservationIgnored private let defaults: UserDefaults
    var enabled: Bool {
        didSet { defaults.set(enabled, forKey: Self.enabledKey) }
    }
    var layout: ExportCameraCaption.Layout {
        didSet { defaults.set(layout.rawValue, forKey: Self.layoutKey) }
    }
    var items: ExportCameraCaption.Items {
        didSet { if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: Self.itemsKey) } }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.bool(forKey: Self.enabledKey)
        layout = defaults.string(forKey: Self.layoutKey).flatMap(ExportCameraCaption.Layout.init(rawValue:)) ?? .bar
        items = defaults.data(forKey: Self.itemsKey).flatMap { try? JSONDecoder().decode(ExportCameraCaption.Items.self, from: $0) }
            ?? ExportCameraCaption.Items()
    }

    /// What a batch carries: the layout, what it says and the language, as they are when it starts. Nil while off.
    struct Setting: Equatable, Hashable, Sendable {
        var layout: ExportCameraCaption.Layout
        var items: ExportCameraCaption.Items
        var language: String
    }

    var current: Setting? {
        guard enabled else { return nil }
        return Setting(layout: layout, items: items, language: Language.shared.current.rawValue)
    }

    /// The border's bottom edge is to hold the caption (`FrameBorder.captionBand`, taken with the border's capture).
    var bandLayout: String? { enabled && layout.onPaper ? layout.rawValue : nil }

    /// A frame's words under `edit`: its file's EXIF and the film it is developed on. Nil when there is nothing to say.
    static func caption(for frame: LibraryFrame, edit: FrameEdit, setting: Setting) -> ExportCameraCaption.Caption? {
        let facts = frame.developSource.map(ExportCameraCaption.Facts.read) ?? ExportCameraCaption.Facts()
        return ExportCameraCaption.caption(facts, items: setting.items, film: filmLine(edit), layout: setting.layout,
                                           language: setting.language)
    }

    /// "Kodak Portra 400 · Supra Endura": the film by its whole name, the paper by its short one. A slide, a scanned
    /// negative or a Digital Intermediate has no paper to name; Apply Film Emulation off, no film.
    static func filmLine(_ edit: FrameEdit) -> String? {
        guard edit.appliesFilm else { return nil }
        let catalog = StockCatalog.shared
        let p = edit.params
        let film = catalog.stock(p.filmStock)?.name ?? p.filmStock
        if catalog.isScanned(p) || p.digitalIntermediateActive(filmIsPositive: false) { return film }
        guard let paper = catalog.stock(p.printStock)?.shortName else { return film }
        return film + " · " + paper
    }
}

extension ExportCameraCaption.Layout {
    var title: String {
        switch self {
        case .bar: L("One Line")
        case .label: L("Centred")
        case .gallery: L("Gallery Label")
        case .photo: L("On the Photo")
        }
    }
}

struct FilmLabCameraCaptionSection: View {
    @KeptSetting("filmlab.export.fold.cameraCaption") private var folded = true
    @Environment(\.accessibilityReduceMotion) private var reduce
    private var settings: FilmLabCameraCaptionSettings { .shared }

    private struct Item: Identifiable {
        let id: String
        let title: String
        let path: WritableKeyPath<ExportCameraCaption.Items, Bool>
    }
    private let choices: [Item] = [
        Item(id: "camera", title: L("Camera"), path: \.camera),
        Item(id: "lens", title: L("Lens"), path: \.lens),
        Item(id: "exposure", title: L("Settings", as: "aperture, shutter, ISO"), path: \.exposure),
        Item(id: "film", title: L("Film"), path: \.film),
        Item(id: "date", title: L("Date"), path: \.date),
    ]

    var body: some View {
        @Bindable var settings = settings
        let on = settings.enabled
        VStack(alignment: .leading, spacing: 0) {
            FilmLabSectionHeader(title: L("Camera Info"), folded: folded, id: "export.cameraCaption",
                                 value: folded ? (on ? settings.layout.title : L("Off")) : nil,
                                 toggleFold: { folded.toggle() }) {
                FilmLabExportSwitch(label: L("Camera Info"), isOn: Binding(get: { on }, set: { value in
                    settings.enabled = value
                    if value { folded = false }
                }))
                    .accessibilityIdentifier("filmlab.export.cameraCaption")
            }
            FilmLabFold(open: !folded) {
                VStack(alignment: .leading, spacing: 8) {
                    // One short line (the owner, 2026-12-26: 「注释太啰嗦了」): what it can say is the chips below.
                    Text(L("From the photo's own data. What it lacks is left out."))
                        .font(Theme.Font.ui(11.5)).foregroundStyle(Theme.dim)
                        .lineLimit(1).minimumScaleFactor(0.85)
                    if on {
                        // The choice under its name, as the other sections' are (`FilmLabExportChoiceLabel`); the chips
                        // below say what they are by being the things themselves.
                        HStack(spacing: 10) {
                            FilmLabExportChoiceLabel(L("Layout"))
                            SegmentedSwitch(options: ExportCameraCaption.Layout.allCases, selection: $settings.layout,
                                            title: { $0.title }, height: 30, track: Theme.card)
                                .accessibilityIdentifier("filmlab.export.cameraCaption.layout")
                        }
                        // Right under the layouts, where 居中 is chosen (the owner, 2026-12-26: the note at the section's
                        // foot 「不明显」), with the border one click away (`FilmLabBorderNeeded`).
                        if settings.layout.onPaper, !FilmLabFrameBorderSettings.shared.current.enabled {
                            FilmLabBorderNeeded()
                        }
                        HStack(spacing: 6) {
                            ForEach(choices) { item in
                                Chip(title: item.title, on: settings.items[keyPath: item.path], height: 26, size: 12, padding: 10) {
                                    settings.items[keyPath: item.path].toggle()
                                }
                                .accessibilityIdentifier("filmlab.export.cameraCaption.\(item.id)")
                            }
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
