//  ExportModeSection.swift — FilmLab's 导出 mode: how the photo leaves the app, in the order it is done.
//
//  The owner (FilmLab, 2026-11-22): "把格式放在冲洗后，写为导出。在导出页面统一进行导出操作". The window's mode row is
//  图库 · 冲洗 · 导出; 导出 is the develop page on its Format step, and its column holds what the Export page's column holds
//  and runs the batch itself (`MacExportRun`, as `MacExportPage` runs it), so nothing about a file is decided elsewhere.
//
//  Redone 2026-11-24 (the owner: "左侧栏设计逻辑有问题。导出按钮应该在最下面。左侧预设按钮并没有做到预设本身的便利性，用户
//  不会去看这些小方块。视觉上就要对"). The column, top to bottom:
//  - `.presets`: what the photo is for — a list, 普通版's places or 专业版's saved recipes (`FilmLabExportList`), the
//    main choice here;
//  - `.details`: 文件 (format, quality, size, colour; folded, the preset set them) and 存到;
//  - `FilmLabExportFooter`, outside the column's scroll: what will be made and where, over the one amber 导出.
//  2026-11-25 ("导出界面只做导出"): the film edge, the date back and the watermark are 个性化's, the mode before this one
//  (`FilmLabPersonalizeColumn`); the foot names which of them the export carries, and while a batch runs it is the
//  tray the pictures land in (`FilmLabExportAnimation.swift`).
//
//  The recipe is the one Settings keeps (`AppSettings.recipe`): what is chosen here is what the next export uses, and
//  what the full Export page opens with.
//
//  2026-11-25, later ("导出页面专业和普通没区别啊，普通的应该直接写用途"): that column is 专业版's. In 普通版 `.presets` is where
//  the picture is going (`FilmLabExportPurposeCards`: 朋友圈, Instagram, 微博, 小红书, 发给朋友, 保存到电脑), there is no 文件
//  (the purpose decides it), and the foot names the purpose. The purpose's recipe is its own
//  (`FilmLabExportPurposeUI.recipe`): `AppSettings.recipe` stays 专业版's, but for 存到 and the naming, which both share.

import SwiftUI

/// What the parts of the 导出 column share: the folder, Finder's panel, and why a start was refused.
@MainActor
@Observable
final class FilmLabExportUI {
    static let shared = FilmLabExportUI()
    /// A check's launch (`--filmlab-export-folder <path>`): that folder for this run, the kept one untouched.
    var folder: URL? = FilmLabCheckArgs.value("--filmlab-export-folder").map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? MacExportFolder.saved()
    var picking = false
    var startsAfterPicking = false
    var refused: String?
}

/// The kept recipe, named as the saved one it matches (as the Export page opens it).
@MainActor
enum FilmLabExportRecipe {
    /// What 导出's button exports with: 专业版's kept recipe, or in 普通版 the chosen purpose's (`FilmLabExportPurposeUI`).
    static func now(_ settings: AppSettings, _ recipes: ExportRecipeStore) -> ExportRecipe {
        FeatureFlags.simpleWindow ? FilmLabExportPurposeUI.shared.recipe(settings) : binding(settings, recipes).wrappedValue
    }

    /// The purpose's sheet 导出's button exports with (普通版's 加白边 / 加黑边); nil in 专业版.
    static func platformPadNow() -> ExportPlatformPad? {
        guard FeatureFlags.simpleWindow else { return nil }
        let ui = FilmLabExportPurposeUI.shared
        return ui.purpose.platformPad(ui.border)
    }

    static func binding(_ settings: AppSettings, _ recipes: ExportRecipeStore) -> Binding<ExportRecipe> {
        Binding(get: {
            var r = ExportRecipe.opening(settings.recipe)
            // A check copy can exercise a specific encoder without replacing the owner's kept recipe.
            if FilmLabCheckArgs.value("--filmlab-export-folder") != nil,
               let word = FilmLabCheckArgs.value("--filmlab-export-format")?.uppercased(),
               let format = ExportRecipe.Format(rawValue: word == "HEIC" ? "HEIF" : word) {
                r.format = format
                r.destination = .files
                r.title = nil
            }
            if let saved = recipes.saved(as: r)
                ?? recipes.recipes.first(where: { ExportRecipe.opening($0).sameSettings(as: r) }) {
                r.id = saved.id
                r.title = saved.title
            }
            return r
        }, set: { settings.recipe = $0 })
    }

    static func sizeTitle(_ size: ExportRecipe.Size) -> String {
        switch size {
        case .longEdge(let e): L("Long edge \(e)")
        case .shortEdge(let e): L("Short edge \(e)")
        default: size.shownTitle
        }
    }

    /// What 个性化 has on for the pictures an export takes, in one line under the summary so nothing is a surprise:
    /// "带片边 · 日期 · 水印"; "部分" before it where only some of a batch have any. Nil where none has.
    static func extras(of ids: [LibraryFrame.ID], model: AppServices) -> String? {
        var edge = 0, date = 0, mark = 0
        for id in ids {
            guard let frame = model.library.frame(id) else { continue }
            let e = model.openSession(id)?.edit ?? frame.edit
            if e.filmEdge.effective && e.appliesFilm || frame.usesEdgeOnly(e) { edge += 1 }
            if FeatureFlags.dateBack, e.dateBack.active, e.appliesFilm, !FilmEdgeOptions.printsNothing(e.dateBack, e.filmEdge) { date += 1 }
            if e.watermarks.contains(where: \.on) { mark += 1 }
        }
        var words: [String] = []
        if edge > 0 { words.append(L("Film edge", as: "the export has one")) }
        if date > 0 { words.append(L("Date", as: "the export has one")) }
        if mark > 0 { words.append(L("Watermark")) }
        guard !words.isEmpty else { return nil }
        let some = ids.count > 1 && [edge, date, mark].contains { $0 > 0 && $0 < ids.count }
        // A list in words, as a sentence lists ("带片边、日期"): no "·" between them (2026-12-26).
        let list = words.joined(separator: L(", ", as: "a list"))
        return some ? L("Some with \(list)") : L("With \(list)", as: "the export carries")
    }

    /// "TIFF 16-bit · ProPhoto · Full", and the quality where the format takes one.
    static func specs(_ r: ExportRecipe, colour: String? = nil) -> String {
        var parts = [r.format.title, colour ?? r.colour.rawValue, sizeTitle(r.size)].filter { !$0.isEmpty }
        if r.format.takesQuality { parts.append(L("Quality \(r.quality)")) }
        return parts.joined(separator: Fmt.dot)
    }
}

/// One choice for all export purposes and presets. A check override lives only in this process.
@MainActor
@Observable
final class FilmLabFrameBorderSettings {
    typealias Border = ExportRecipe.FrameBorder
    static let shared = FilmLabFrameBorderSettings()
    static let offersBlack = true
    private static let key = "filmlab.export.frameBorder"
    private let checking: Bool
    var choice: Border {
        didSet {
            if !checking, let data = try? JSONEncoder().encode(choice) {
                UserDefaults.standard.set(data, forKey: Self.key)
            }
        }
    }

    private init() {
        if FilmLabCheckCopy.isOne, let percent = FilmLabCheckArgs.value("--filmlab-export-frame").flatMap(Int.init),
           (1...25).contains(percent) {
            checking = true
            choice = Border(percent: percent, colour: FilmLabCheckArgs.value("--filmlab-export-frame-colour") == "black" ? .black : .white)
        } else {
            checking = false
            choice = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Border.self, from: $0) }
                ?? Border(enabled: false)
        }
    }

    var current: Border {
        var result = choice
        result.percent = result.percent.clamped(to: 1...25)
        if !Self.offersBlack { result.colour = .white }
        return result
    }

    func capture(_ recipe: ExportRecipe) -> ExportRecipe {
        var result = recipe
        if recipe.frame == nil {
            var border = current
            // 导出's FilmLab mark on the paper widens the bottom edge for it (`ExportFrameLayout.make`).
            border.markBand = FilmLabCreditMarkSettings.shared.reservesBand ? true : nil
            // 相机信息's bar or caption widens it too (`ExportCaptionMetrics.band`).
            border.captionBand = FilmLabCameraCaptionSettings.shared.bandLayout
            result.frame = border
        }
        return result
    }
}

/// Said where a choice that goes on the border is made while there is no border (相机信息's 一行 / 居中 / 画廊标签, the
/// FilmLab mark's 白边): what happens instead, and the border turned on in one click. The owner, 2026-12-26: 「相机信息选
/// 居中时，提示要用白边的信息不明显」 — it was a grey line at the section's foot, under the chips. The border's own
/// section is left folded as it is: the picture shows the border arrive, and the choice just made stays under the hand.
struct FilmLabBorderNeeded: View {
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(Theme.Font.ui(12, .semibold)).foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text(L("Needs Border All Around. Without it, this goes on the photo."))
                .font(Theme.Font.ui(12, .medium)).foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                // As the border's own switch turns it on: the canvas grows its sheet on the same curve.
                withAnimation(reduce || FilmLabExportPreviewMotion.calmCheck ? FilmLabExportPreviewMotion.crossfade : FilmLabExportPreviewMotion.near) {
                    FilmLabFrameBorderSettings.shared.choice.enabled = true
                }
            } label: {
                Text(L("Turn On", as: "a setting"))
                    .font(Theme.Font.ui(12, .semibold)).foregroundStyle(Theme.onSelection).lineLimit(1).fixedSize()
                    .padding(.horizontal, 10).frame(height: 24)
                    .background(Theme.accent, in: Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(PressStyle())
            .help(L("Turn on Border All Around"))
            .accessibilityLabel(L("Turn on Border All Around"))
            .accessibilityIdentifier("filmlab.export.borderNeeded.on")
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(Theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.accent.opacity(0.45), lineWidth: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filmlab.export.borderNeeded")
    }
}

struct FilmLabFrameBorderSection: View {
    private enum Width: Int, CaseIterable {
        case thin = 3, medium = 6, wide = 10, custom = 0
        var title: String {
            switch self {
            case .thin: L("Thin")
            case .medium: L("Medium")
            case .wide: L("Wide")
            case .custom: L("Custom")
            }
        }
    }
    @KeptSetting("filmlab.export.fold.frame") private var folded = true
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var custom = false
    private var settings: FilmLabFrameBorderSettings { .shared }

    var body: some View {
        @Bindable var settings = settings
        let frame = settings.current
        let pro = !FeatureFlags.simpleWindow
        let width = pro && custom ? Width.custom : (Width(rawValue: frame.percent) ?? .custom)
        let colour = frame.colour == .black ? L("Black") : L("White")
        let summary = frame.enabled ? "\(frame.percent)%" + Fmt.dot + colour : L("Off")
        VStack(alignment: .leading, spacing: 0) {
            FilmLabSectionHeader(title: L("Border All Around"), folded: folded, id: "export.frame",
                                 value: folded ? summary : (frame.enabled ? "\(frame.percent)%" : nil),
                                 toggleFold: { folded.toggle() }) {
                FilmLabExportSwitch(label: L("Border All Around"), isOn: Binding(get: { frame.enabled }, set: { on in
                    settings.choice.enabled = on
                    if on { folded = false }
                }))
                    .accessibilityIdentifier("filmlab.export.frame")
            }
            FilmLabFold(open: !folded) {
                // No note (the owner, 2026-12-26: 「注释太啰嗦了」): the name says it, and the picture shows it.
                // Each choice under its name (`FilmLabExportChoiceLabel`).
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                    if frame.enabled {
                        GridRow {
                            FilmLabExportChoiceLabel(L("Width"))
                            SegmentedSwitch(options: pro ? Width.allCases : [.thin, .medium, .wide],
                                            selection: Binding(get: { width }, set: { picked in
                                                custom = picked == .custom
                                                if !custom { settings.choice.percent = picked.rawValue }
                                            }), title: \.title, height: 30, track: Theme.card)
                        }
                        if pro, width == .custom {
                            GridRow {
                                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                                Stepper(value: Binding(get: { frame.percent }, set: { custom = true; settings.choice.percent = $0 }),
                                        in: 1...25) { Text("\(frame.percent)%").monospacedDigit() }
                            }
                        }
                        // The owner, 2026-12-09: "两种模式都能选黑白". As large as the widths.
                        if FilmLabFrameBorderSettings.offersBlack {
                            GridRow {
                                FilmLabExportChoiceLabel(L("Colour", as: "a border's"))
                                SegmentedSwitch(options: ExportRecipe.FrameBorder.Colour.allCases, selection: $settings.choice.colour,
                                                title: { $0 == .black ? L("Black") : L("White") }, height: 30, track: Theme.card)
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
                   value: frame.enabled)
    }
}

/// Read source profiles off the UI thread, only for plans that can paste the original at Full.
private struct WithExportProfile<Content: View>: View {
    let recipe: ExportRecipe
    let ids: [LibraryFrame.ID]
    @Environment(AppServices.self) private var model
    @ViewBuilder let content: (String) -> Content

    private struct Query: Equatable, Sendable {
        let recipe: ExportRecipe
        let frames: [LibraryFrame]
    }
    @State private var resolved: Query?
    @State private var name = ""

    var body: some View {
        let query = Query(recipe: recipe, frames: ids.compactMap { id in
            guard var f = model.library.frame(id) else { return nil }
            if let edit = model.openSession(id)?.edit { f.edit = edit }
            return f
        })
        let hasOriginal = query.frames.contains { $0.usesEdgeOnly($0.edit) }
        content(hasOriginal ? (resolved == query ? name : "") : recipe.colour.rawValue)
            .task(id: query) {
                guard hasOriginal else { return }
                #if SPK_ENGINE
                let target = OutputTransformer.Target(recipe.colour).colorSpace
                var first: CGColorSpace?
                var label = recipe.colour.rawValue
                for f in query.frames {
                    guard !Task.isCancelled else { return }
                    var space = target
                    var sourceName: String?
                    if f.usesEdgeOnly(f.edit), f.edit.geometry.isIdentity, !f.edit.editPassActs,
                       model.darkroom.sceneAsk(f, edit: f.edit, longEdge: nil, cut: f.edit.geometry) == nil {
                        let made = model.exporter.prepared(f, recipe)
                        if !made.fromPreview, !made.plan.unavailable, made.plan.decodeLongEdge == nil,
                           let picture = made.plan.edgeOnly?.picture, let url = made.source,
                           let profile = await Task.detached(priority: .utility, operation: {
                               guard let src = EdgeOnlyComposite.Source(url), src.width == picture.width, src.height == picture.height, let rgb = src.rgb else {
                                   return nil as (CGColorSpace, String?)?
                               }
                               return (rgb, src.profileName ?? (rgb.name as String?))
                           }).value {
                            space = profile.0
                            sourceName = profile.1 ?? L("Original")
                        }
                    }
                    if let first, !CFEqual(first, space) {
                        let icc = first.copyICCData() as Data?
                        if icc == nil || icc != (space.copyICCData() as Data?) {
                            label = L("Mixed colour profiles")
                            break
                        }
                    }
                    first = space
                    if let sourceName { label = sourceName }
                }
                guard !Task.isCancelled else { return }
                name = label
                #else
                name = recipe.colour.rawValue
                #endif
                resolved = query
            }
    }
}

struct ExportModeSection: View {
    enum Part { case presets, details }

    /// The pictures the button exports: the develop page's (`DevelopWorkspace.exportIDs`).
    let frameIDs: [LibraryFrame.ID]
    var part: Part = .presets

    @Environment(AppSettings.self) private var settings
    @Environment(ExportRecipeStore.self) private var recipes
    @Environment(AppServices.self) private var model

    private var ui: FilmLabExportUI { .shared }

    private var checkingFolder: Bool {
        CommandLine.arguments.contains("--filmlab-export-newfolder")
            || FilmLabCheckArgs.value("--filmlab-export-newfolder-make") != nil
    }

    /// The sizes offered here: the original's own, two pixel counts and three long edges; a custom size a recipe
    /// already has stays in the list.
    private func sizes(_ current: ExportRecipe.Size) -> [ExportRecipe.Size] {
        var list: [ExportRecipe.Size] = [.full, .megapixels(24), .megapixels(12), .longEdge(4096), .longEdge(2048), .longEdge(1080)]
        if !list.contains(current), current != .preview { list.append(current) }
        return list
    }

    /// The sections fold like 冲洗's, each saying what it is set to in its header. 文件 starts folded: the preset set it.
    @KeptSetting("filmlab.export.fold.presets") private var presetsFolded = false
    @KeptSetting("filmlab.export.fold.file2") private var fileFolded = true
    @KeptSetting("filmlab.export.fold.save") private var saveFolded = false

    var body: some View {
        switch part {
        case .presets: presets
        case .details: details
        }
    }

    // MARK: 用途

    private var presets: some View {
        let recipe = FilmLabExportRecipe.binding(settings, recipes)
        let simple = FeatureFlags.simpleWindow
        return VStack(alignment: .leading, spacing: 0) {
            FilmLabSectionHeader(title: L("What is it for?"), folded: presetsFolded, id: "export.presets", rule: false,
                                 value: presetsFolded ? (simple ? FilmLabExportPurposeUI.shared.purpose.name : recipe.wrappedValue.name) : nil) {
                presetsFolded.toggle()
            }
            FilmLabFold(open: !presetsFolded) {
                if simple {
                    // 普通版: where it is going, not what format it is (`FilmLabExportPurpose.swift`).
                    FilmLabExportPurposeCards(frameIDs: frameIDs)
                        .padding(.top, 2).padding(.bottom, 10)
                } else {
                    RecipeChips(recipe: recipe, admit: { ExportRecipe.opening($0) }, wraps: true, list: true)
                        .padding(.top, 2).padding(.bottom, 10)
                }
            }
        }
        .filmLabFoldAnimation(value: presetsFolded)
        .filmLabFoldCheck("export", section: "export.presets", open: !presetsFolded) { presetsFolded.toggle() }
        // 预览效果 is this column's: leaving 导出 puts the photo back.
        .onDisappear { FilmLabExportPurposeUI.shared.previewing = false }
    }

    // MARK: 文件 and 存到

    private var details: some View {
        @Bindable var ui = ui
        let recipe = FilmLabExportRecipe.binding(settings, recipes)
        let r = recipe.wrappedValue
        // 普通版 has no 文件: the purpose decides the file, and says what it is on its card.
        let simple = FeatureFlags.simpleWindow
        return VStack(alignment: .leading, spacing: 0) {
            if !simple {
                // Folded, the header says the file, as every section's says its own; open, its rows do, and the foot.
                WithExportProfile(recipe: r, ids: frameIDs) { colour in
                    FilmLabSectionHeader(title: L("File"), folded: fileFolded, id: "export.file",
                                         value: fileFolded ? FilmLabExportRecipe.specs(r, colour: colour) : nil) { fileFolded.toggle() }
                }
                FilmLabFold(open: !fileFolded) {
                    FilmLabExportFileRows(recipe: recipe, sizes: sizes(r.size))
                        .padding(.horizontal, 16)
                        .padding(.bottom, 16)
                }
                FilmLabExportCreditSection()
            }
            FilmLabFrameBorderSection()
            FilmLabCreditMarkSection()
            FilmLabCameraCaptionSection()
            FilmLabSectionHeader(title: L("Save to"), folded: saveFolded, id: "export.save",
                                 value: r.destination == .files ? ui.folder.map { MacExportFolder.place($0) } : r.destination.shownTitle) {
                saveFolded.toggle()
            }
            FilmLabFold(open: !saveFolded) {
                VStack(alignment: .leading, spacing: 8) {
                    SegmentedSwitch(options: ExportRecipe.Destination.allCases, selection: recipe.destination,
                                    title: \.shownTitle, height: 28, track: Theme.card)
                    // A folder check stays visible even if the kept recipe happens to be Share.
                    if r.destination == .files || checkingFolder { folderField }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .filmLabFoldAnimation(value: [fileFolded, saveFolded])
        // The mark's code and faces and these photographs' facts, made before a switch's first press asks for them.
        .task(id: frameIDs) {
            FilmLabExportWarm.run(sources: frameIDs.prefix(8).compactMap { model.library.frame($0)?.developSource })
        }
        .onAppear {
            if checkingFolder { saveFolded = false }
        }
    }

    /// The inline editor owns only the folder UI; the footer keeps the existing system picker.
    private var folderField: some View { FilmLabExportFolderField() }

}

/// A choice of 导出's sections as 个性化 › 片边 › 外观 lays its own out (the film-edge column's layout A, the owner's
/// pick): the choice's name, then its choices, on one line — in a `Grid`, so a section's names share a column. Two
/// rows of unnamed segments said nothing of what they chose (2026-12-26: 细 中 宽 over 白 黑).
struct FilmLabExportChoiceLabel: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(Theme.Font.ui(12.5, .medium)).foregroundStyle(Theme.secondaryText).lineLimit(1).fixedSize()
    }
}

/// 专业版's 文件: 格式, 质量, 尺寸, 色彩, each its name and its choice on one line, as every other section of the column
/// (`FilmLabExportChoiceLabel`; the owner, 2026-12-26: 「你 pro 的界面也没改」). It was the Export page's boxed rows, in
/// their own larger type.
struct FilmLabExportFileRows: View {
    @Binding var recipe: ExportRecipe
    let sizes: [ExportRecipe.Size]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
            GridRow {
                FilmLabExportChoiceLabel(L("Format"))
                SegmentedSwitch(options: ExportRecipe.Format.allCases, selection: $recipe.format, title: \.rawValue,
                                height: 30, track: Theme.card)
                    .accessibilityIdentifier("filmlab.export.format")
            }
            GridRow {
                FilmLabExportChoiceLabel(L("Quality"))
                QualityControl(recipe: $recipe, size: 12.5).frame(height: 30)
            }
            if recipe.mayBand {
                GridRow {
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    Text(L("In 8 bits ProPhoto can band in smooth tones")).font(Theme.Font.ui(11.5)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            GridRow {
                FilmLabExportChoiceLabel(L("Size"))
                choice(FilmLabExportRecipe.sizeTitle(recipe.size), label: L("Size")) {
                    ForEach(sizes, id: \.self) { size in
                        item(FilmLabExportRecipe.sizeTitle(size), on: size == recipe.size) { recipe.size = size }
                    }
                }
                .accessibilityIdentifier("filmlab.export.size")
            }
            GridRow {
                FilmLabExportChoiceLabel(L("Colour"))
                choice(recipe.colour.fullName, label: L("Colour")) {
                    ForEach(ExportRecipe.Colour.allCases, id: \.self) { colour in
                        item(colour.fullName, on: colour == recipe.colour) { recipe.colour = colour }
                    }
                }
                .accessibilityIdentifier("filmlab.export.colour")
            }
        }
    }

    @ViewBuilder private func item(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { if on { Label(title, systemImage: "checkmark") } else { Text(title) } }
    }

    /// A choice too long for segments: its value on the segments' own track, and a menu wherever that is clicked (尺寸's
    /// was its few words alone).
    private func choice<Items: View>(_ value: String, label: String, @ViewBuilder items: @escaping () -> Items) -> some View {
        Menu(content: items) {
            HStack(spacing: 6) {
                Text(value).font(Theme.Font.ui(12.5, .medium)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 6)
                Image(systemName: "chevron.up.chevron.down").font(Theme.Font.ui(10, .semibold)).foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity).frame(height: 30)
            .background(Theme.card, in: Capsule())
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(PressStyle(scale: 1))
        .menuIndicator(.hidden)
        .accessibilityLabel(label + ", " + value)
    }
}

/// A section's switch in its title line: the column's own (`SpkToggle`, compact, as 冲洗's and 个性化's are). The
/// system's switch is drawn finger-sized under Catalyst's scaled idiom, larger than the title beside it.
struct FilmLabExportSwitch: View {
    let label: String
    @Binding var isOn: Bool
    var body: some View {
        SpkToggle(isOn: $isOn, size: .compact)
            .accessibilityLabel(label)
            .accessibilityValue(isOn ? L("On") : L("Off"))
    }
}

/// The 导出 column's foot, pinned under its scroll (the owner: "导出按钮应该在最下面"): what will be made and where, how many,
/// then the one amber 导出; while the batch runs, its progress, its problems and Stop in the button's place.
struct FilmLabExportFooter: View {
    let frameIDs: [LibraryFrame.ID]
    var current: UUID? = nil
    private var sourcePlan: FilmLabSourceExportPlan {
        current.map { MacDevelopExport.plan(current: $0, model: model) } ?? FilmLabSourceExportPlan(requested: frameIDs, library: model.library)
    }

    @Environment(AppSettings.self) private var settings
    @Environment(ExportService.self) private var exporter
    @Environment(ExportRecipeStore.self) private var recipes
    @Environment(AppServices.self) private var model

    private var ui: FilmLabExportUI { .shared }
    private var run: MacExportRun { .shared }
    // The animation never holds the next export: a new batch replaces a show still in its end hold (`start` resets it).
    private var busy: Bool { run.isRunning || exporter.isExporting }

    var body: some View {
        @Bindable var ui = ui
        let r = recipeNow
        let show = FilmLabExportShow.shared
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if show.hasRun {
                    FilmLabExportTray()
                } else {
                    summary(r)
                }
            }
            .frame(height: 72, alignment: .leading)
            .transition(.opacity)
            // Animate this content only. Animating the whole foot also interpolated the Stop/Export fill,
            // briefly turning amber brown when the export finished.
            .animation(FilmLabExportMotion.fade(0.2), value: show.hasRun)
            if let refused = ui.refused {
                Text(refused).font(Theme.Font.ui(12, .medium)).foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if busy {
                button(L("Stop"), primary: false) {
                    show.requestStop()
                    if show.demo { FilmLabExportCheck.stop() } else { run.stop() }
                }
                    .accessibilityIdentifier("filmlab.export.stop")
            } else {
                FilmLabSourceExportControls(sourcePlan) {
                    button(frameIDs.count > 1 ? L("Export \(frameIDs.count) Pictures") : L("Export"),
                           enabled: !frameIDs.isEmpty) { start(r) }
                        .keyboardShortcut(.return, modifiers: .command)
                        .accessibilityIdentifier("filmlab.export.go")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.chrome)
        .overlay(alignment: .top) { Rectangle().fill(Theme.rule).frame(height: 1) }
        .fileImporter(isPresented: $ui.picking, allowedContentTypes: [.folder]) { result in
            let begins = ui.startsAfterPicking
            ui.startsAfterPicking = false
            guard case .success(let url) = result else { FilmLabExportFolderEditor.shared.pickerCancelled(); return }
            ui.folder = url
            MacExportFolder.remember(url)
            FilmLabExportFolderEditor.shared.picked(url)
            if begins { start(r, folder: url) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filmlab.export.footer")
        .task {
            FilmLabExportCheck.launch(model: model, current: frameIDs.first) { chosen in
                guard !busy, let current = frameIDs.first else { return }
                start(recipeNow, checkFrames: chosen ?? MacDevelopExport.ids(current: current, model: model))
            }
        }
        .task {
            if FeatureFlags.simpleWindow { await FilmLabExportPurposeUI.shared.trimIfAsked(model: model) }
        }
    }

    /// What the button exports with: 专业版's kept recipe, or in 普通版 the chosen purpose's (`FilmLabExportPurposeUI`).
    private var recipeNow: ExportRecipe { FilmLabExportRecipe.now(settings, recipes) }

    /// The summary's first line: "TIFF 16-bit · ProPhoto · Full", or in 普通版 "JPEG · 约 2.4 MB".
    private func headline(_ r: ExportRecipe, colour: String) -> String {
        // Apart by space alone: a few short facts in a line need no "·" between them (2026-12-26; both editions).
        facts(r, colour: colour).replacingOccurrences(of: Fmt.dot, with: "   ")
    }

    private func facts(_ r: ExportRecipe, colour: String) -> String {
        guard FeatureFlags.simpleWindow else {
            let recipe = FilmLabFrameBorderSettings.shared.capture(r)
            if recipe.frame?.enabled == true {
                let size = FilmLabExportSizeEstimate.summary(recipe, frameIDs: frameIDs, model: model)
                return [size, colour, FilmLabExportRecipe.sizeTitle(r.size)].filter { !$0.isEmpty }.joined(separator: Fmt.dot)
            }
            return FilmLabExportRecipe.specs(r, colour: colour)
        }
        let specs = FilmLabExportPurposeUI.shared.purpose.specs(frameIDs: frameIDs, model: model)
        return colour.isEmpty ? specs : specs + Fmt.dot + colour
    }

    /// "TIFF 16-bit · ProPhoto · Full" over "→ ericxu › Desktop", the count at the right.
    private func summary(_ r: ExportRecipe) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                WithExportProfile(recipe: r, ids: frameIDs) { colour in
                    Text(headline(r, colour: colour)).font(Theme.Font.ui(12, .medium)).foregroundStyle(Theme.text)
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .accessibilityIdentifier("filmlab.export.headline")
                }
                HStack(spacing: 4) {
                    Image(systemName: r.destination == .files ? "folder" : "square.and.arrow.up").font(Theme.Font.ui(10.5))
                    Text(r.destination == .files ? (ui.folder.map { MacExportFolder.place($0) } ?? L("No folder yet"))
                                                 : r.destination.shownTitle)
                        .lineLimit(1).truncationMode(.middle)
                }
                .font(Theme.Font.ui(11.5)).foregroundStyle(Theme.dim)
                if let extras = FilmLabExportRecipe.extras(of: frameIDs, model: model) {
                    Text(extras).font(Theme.Font.ui(11.5)).foregroundStyle(Theme.secondaryText).lineLimit(1)
                        .accessibilityIdentifier("filmlab.export.extras")
                }
            }
            Spacer(minLength: 6)
            Text(frameIDs.count == 1 ? L("1 photo") : L("\(frameIDs.count) photos")).font(Theme.Font.ui(12, .semibold)).monospacedDigit()
                .foregroundStyle(Theme.secondaryText).fixedSize()
        }
    }

    /// The column's one big action: amber, squared like the bar's 导出.
    private func button(_ title: String, primary: Bool = true, enabled: Bool = true,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if primary { Image(systemName: "square.and.arrow.up").font(Theme.Font.ui(14, .semibold)) }
                Text(title).font(Theme.Font.ui(14, .semibold))
            }
            .foregroundStyle(primary ? Theme.onSelection : Theme.text)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .background(primary ? Theme.accent : Theme.card, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .transaction { $0.animation = nil }
    }

    private func start(_ recipe: ExportRecipe, folder chosen: URL? = nil, checkFrames: [LibraryFrame.ID]? = nil) {
        let plan = checkFrames.map { FilmLabSourceExportPlan(requested: $0, library: model.library) } ?? sourcePlan
        let frameIDs = plan.connectedIDs
        guard !frameIDs.isEmpty else { return }
        ui.refused = nil
        let folder = chosen ?? ui.folder
        // Files with no folder yet (or one that has gone): Finder's panel first, then the batch.
        if recipe.destination == .files, folder.map({ FileManager.default.fileExists(atPath: $0.path) }) != true {
            ui.startsAfterPicking = true
            ui.picking = true
            return
        }
        // A check's export leaves the kept recipe as it is (it is the same one unless the check chose another); so does
        // 普通版's, whose recipe is its purpose's and not the kept one.
        if FilmLabCheckArgs.value("--filmlab-export-folder") == nil, !FeatureFlags.simpleWindow { settings.recipe = recipe }
        let purposeUI = FilmLabExportPurposeUI.shared
        let platformPad = FeatureFlags.simpleWindow ? purposeUI.purpose.platformPad(purposeUI.border) : nil
        FilmLabExportShow.shared.reset()
        if !run.start(frameIDs, offline: sourcePlan.offlineCount, recipe: recipe, folder: folder, exporter: exporter, platformPad: platformPad) {
            ui.refused = L("The export could not begin. Try again in a moment.")
        }
    }
}
