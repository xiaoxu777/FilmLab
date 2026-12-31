//  MaskRows.swift — a photograph's masks on the 蒙版 page (方案 A, 2026-12-26, drawing A-1's 3; design/masks/MASKS-SPEC.md
//  §2, §4, §5, §7, §9): a mask's row, and folded in under the picked one what it is made of — its parts, each with its
//  join, its eye and ×, and 添加 · 减去 · 相交 to join another.
//
//  Before, a mask was a 28-high row in the 图层 card, its parts were a section of a page further down, and joining one was
//  a menu behind 组合蒙版. All of it acts on the edit (`OpenFrameSession`'s layer acts), and every act is one step of Undo.

import Metal
import SwiftUI
import UIKit

// MARK: - a mask's thumbnail

/// The rows' thumbnails: each layer's mask white on black, baked small by the same baker the develop's planes are
/// (`MaskBaker`, at an 84 px long edge — 2x the 42 × 28 slot) and kept by what it is made of (`MaskBaker.planeKey`), so a
/// rename, an opacity or a delta draws no new one. A mask that cannot be baked (a found part whose picture is not
/// here: M1c's) is drawn black, as an empty one is.
@MainActor @Observable
final class MaskThumbnails {
    static let shared = MaskThumbnails()
    static let longEdge = 84

    private var pictures: [String: UIImage] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    /// Each layer's last picture: what its row shows while a tool's drag is under way (M1c step 0c: a thumbnail asked at
    /// every move was a bake on the same baker as the overlay's, and a picture for the main actor to hand the row, at
    /// every pointer event). The row catches up at the lift.
    @ObservationIgnored private var lastOf: [UUID: UIImage] = [:]

    func picture(_ layer: LocalLayer, source: PixelSize) -> UIImage? {
        let key = MaskBaker.planeKey(layer, source: source, maxLongEdge: Self.longEdge)
        if let p = pictures[key] { lastOf[layer.id] = p; return p }
        if MaskTools.shared.dragging, let held = lastOf[layer.id] { return held }
        guard !asked.contains(key), source.width > 0, source.height > 0, let device = MTLCreateSystemDefaultDevice() else { return nil }
        asked.insert(key)
        if asked.count > 256 { asked.removeAll(); pictures.removeAll() }
        Task { [weak self] in
            guard let baker = try? SceneLayerWire.baker(for: device),
                  let plane = try? await baker.bake(layer, source: source, maxLongEdge: Self.longEdge),
                  let image = Self.image(plane) else { return }
            self?.pictures[key] = image
        }
        return nil
    }

    /// A plane's 16 bits as an 8-bit grey picture.
    nonisolated static func image(_ plane: MaskPlane) -> UIImage? {
        let bytes = plane.values.map { UInt8(min(255, (Double($0) / 65535 * 255).rounded())) }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(width: plane.width, height: plane.height, bitsPerComponent: 8, bitsPerPixel: 8,
                               bytesPerRow: plane.width, space: CGColorSpaceCreateDeviceGray(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// The two gradients' glyphs, which no symbol says (MASKS-SPEC §2): a rounded rectangle fading left to right, a
/// circle fading from its centre. Every other part's glyph is Apple's symbol (`MaskRules.symbol`).
struct MaskGlyph: View {
    let symbol: String
    var size: CGFloat = 13
    var color: Color = Theme.secondaryText

    var body: some View {
        switch symbol {
        case "linear":
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(LinearGradient(colors: [color, color.opacity(0.12)], startPoint: .leading, endPoint: .trailing))
                .overlay(RoundedRectangle(cornerRadius: 2.5, style: .continuous).strokeBorder(color.opacity(0.7), lineWidth: 0.8))
                .frame(width: size * 15 / 13, height: size * 12 / 13)
        case "radial":
            Circle()
                .fill(RadialGradient(colors: [color, color.opacity(0.12)], center: .center, startRadius: 0, endRadius: size * 0.54))
                .overlay(Circle().strokeBorder(color.opacity(0.7), lineWidth: 0.8))
                .frame(width: size * 14 / 13, height: size * 14 / 13)
        default:
            Image(systemName: symbol).font(.system(size: size, weight: .medium)).foregroundStyle(color)
        }
    }
}

// MARK: - a mask's row

/// The mask white on black, its name (a double-click renames it in place), and at the end its mark, its opacity where it
/// is not 100, ⋯ while it is picked, and its eye, a real switch (MASKS-SPEC §4.2). One click picks it.
struct MaskLayerRowView: View {
    let row: LayerRow
    let layer: LocalLayer
    let picked: Bool
    let source: PixelSize
    let session: OpenFrameSession
    @State private var renaming = false
    @State private var draft = ""
    @FocusState private var nameFocused: Bool
    private var thumbnails: MaskThumbnails { .shared }

    private var off: Bool { row.eye == .off }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                thumbnail
                    .frame(width: LayerRowMetric.thumbnail.width, height: LayerRowMetric.thumbnail.height)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .opacity(off ? 0.4 : 1)
                name.padding(.leading, 11)
                Spacer(minLength: 8)
                trailing
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            // The pick is at once; a second click within the double-click's time renames. One gesture waiting for the
            // other would hold every pick back by that time. Not on ⋯ and the eye: two quick clicks there are two clicks.
            .onTapGesture { if !picked { session.pick(row: row.pick) } }
            .simultaneousGesture(TapGesture(count: 2).onEnded { startRenaming() })
            if picked { LayerRowMenu { MaskLayerMenu(session: session, layer: layer, rename: startRenaming) } }
            eye
        }
        .padding(.horizontal, 10)
        .frame(height: LayerRowMetric.height)
        .contentShape(Rectangle())
        .contextMenu { MaskLayerMenu(session: session, layer: layer, rename: startRenaming) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(row.name)
        .accessibilityValue(value)
        .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default) { session.pick(row: row.pick) }
        .accessibilityAction(named: L("Rename")) { startRenaming() }
        .accessibilityAction(named: L("Duplicate Mask")) { session.duplicateLayer(layer.id) }
        .accessibilityAction(named: L("Invert")) { session.setLayerInverted(layer.id, !layer.invert) }
        .accessibilityAction(named: MaskRules.switchTitle(to: layer.stage == .scene ? .finished : .scene)) {
            session.switchStage(layer.id, to: layer.stage == .scene ? .finished : .scene)
        }
        .accessibilityAction(named: L("Delete Mask")) { session.removeLayer(layer.id) }
        .accessibilityIdentifier("layers.row." + row.key)
        .onChange(of: nameFocused) { _, focused in if !focused, renaming { finishRenaming() } }
        #if DEBUG
        // Where the row is in the window, for `--masks-check` to open its menu as a secondary click does.
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { MaskRowFrames.frames[layer.id] = $0 }
        #endif
        // 重命名 asked for from a menu that is not this row's own.
        .onChange(of: LayersStage.shared.renaming, initial: true) { _, id in
            guard id == layer.id else { return }
            LayersStage.shared.renaming = nil
            startRenaming()
        }
    }

    /// "冲洗前，不透明度 60 %，已启用" (MASKS-SPEC §9); and what the mark says, where the row wears it.
    private var value: String {
        let percent = "\(Int((min(max(layer.opacity, 0), 1) * 100).rounded())) %"
        let base = L("\(MaskRules.word(layer.stage)), opacity \(percent), \(layer.on ? L("on") : L("off"))")
        if MaskFinding.shared.missing[layer.id] != nil { return base + ", " + L("This mask’s picture is missing.") }
        if row.marked { return base + ", " + L("Lens correction changed: the mask may have moved.") }
        return base
    }

    private var eye: some View {
        Button { session.setLayerOn(layer.id, !layer.on) } label: {
            Image(systemName: off ? "eye.slash" : "eye").font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(off ? Theme.dim : Theme.secondaryText)
                .frame(width: 28, height: LayerRowMetric.height).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, -4)
        .help(layer.on ? L("Turn This Mask Off") : L("Turn This Mask On"))
        .accessibilityLabel(layer.on ? L("Turn This Mask Off") : L("Turn This Mask On"))
        .accessibilityValue(layer.on ? L("on") : L("off"))
        .accessibilityAddTraits(.isToggle)
        .accessibilityIdentifier("layers.eye." + row.key)
    }

    @ViewBuilder private var thumbnail: some View {
        if let picture = thumbnails.picture(layer, source: source) {
            Image(uiImage: picture).resizable().interpolation(.medium).aspectRatio(contentMode: .fill)
        } else {
            // An empty mask, and one still being baked: all black (MASKS-SPEC §4.2).
            Color.black
        }
    }

    @ViewBuilder private var name: some View {
        if renaming {
            TextField("", text: $draft)
                .textFieldStyle(.plain)
                .font(Theme.Font.ui(13.5, .semibold))
                .foregroundStyle(Theme.text)
                .focused($nameFocused)
                .onSubmit { finishRenaming() }
                .onKeyPress(.escape) { renaming = false; MacLibraryBrowser.shared.typing = false; return .handled }
                .accessibilityIdentifier("layers.rename")
        } else {
            Text(row.name)
                .font(Theme.Font.ui(13.5, picked ? .semibold : .medium))
                .foregroundStyle(off ? Theme.dim : Theme.text)
                .lineLimit(1)
        }
    }

    @ViewBuilder private var trailing: some View {
        HStack(spacing: 10) {
            if row.marked || MaskFinding.shared.missing[layer.id] != nil {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.accent)
                    .accessibilityHidden(true)
            }
            if let opacity = row.opacityText {
                Text(opacity).font(Theme.Font.ui(12, .medium).monospacedDigit()).foregroundStyle(Theme.dim).lineLimit(1)
                    .padding(.trailing, picked ? 0 : 8)
            }
        }
    }

    private func startRenaming() {
        guard !renaming else { return }
        draft = layer.name
        renaming = true
        // A field has the keys: ↑ ↓ and ⌫ are the field's while it is (trap 32).
        MacLibraryBrowser.shared.typing = true
        DispatchQueue.main.async { nameFocused = true }
    }

    private func finishRenaming() {
        guard renaming else { return }
        renaming = false
        MacLibraryBrowser.shared.typing = false
        session.renameLayer(layer.id, draft)
    }
}

/// A mask's menu (drawing 18; ⋯ and the secondary click are one list): 重命名, 复制蒙版, 显示蒙版 `M`, 仅显示蒙版 `⌥M`,
/// 反相, 改为冲洗前 or 冲洗后调整 with 调整从零开始 under it, 删除蒙版. The two views act on the picked mask (they are the
/// page's), so a row's menu picks its row first.
struct MaskLayerMenu: View {
    let session: OpenFrameSession
    let layer: LocalLayer
    let rename: () -> Void

    var body: some View {
        let other: LayerStage = layer.stage == .scene ? .finished : .scene
        Button(action: rename) { Label(L("Rename"), systemImage: "pencil") }
        Button { session.duplicateLayer(layer.id) } label: { Label(L("Duplicate Mask"), systemImage: "plus.square.on.square") }
        Divider()
        let tools = MaskTools.shared
        Button { session.pick(row: .mask(layer.id)); tools.alone = false; tools.held.toggle() } label: {
            Label(L("Show Mask"), systemImage: tools.held && session.maskPick == layer.id ? "checkmark" : "eye")
        }
        Button { session.pick(row: .mask(layer.id)); tools.alone.toggle() } label: {
            Label(L("Show Mask Alone"), systemImage: tools.alone && session.maskPick == layer.id ? "checkmark" : "circle.lefthalf.filled")
        }
        Divider()
        Button { session.setLayerInverted(layer.id, !layer.invert) } label: {
            Label(L("Invert"), systemImage: layer.invert ? "checkmark" : "circle.righthalf.filled")
        }
        Divider()
        Button { session.switchStage(layer.id, to: other) } label: {
            Label(MaskRules.switchTitle(to: other), systemImage: "arrow.left.arrow.right")
            Text(L("its adjustments start again"))
        }
        Divider()
        Button(role: .destructive) { session.removeLayer(layer.id) } label: { Label(L("Delete Mask"), systemImage: "trash") }
    }
}

#if DEBUG
/// Each mask row's frame in the window, by layer: `MacMasksCheck` opens a row's menu at it.
@MainActor enum MaskRowFrames { static var frames: [UUID: CGRect] = [:] }
#endif

// MARK: - what the picked mask is made of

/// The parts in order, each with its join's glyph, and 添加 · 减去 · 相交 under them. In the picked mask's own ground, lined
/// up with its name.
struct MaskParts: View {
    let session: OpenFrameSession
    let layer: LocalLayer
    private var tools: MaskTools { .shared }
    private var finding: MaskFinding { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(layer.parts.enumerated()), id: \.element.id) { i, part in
                MaskPartRow(session: session, layer: layer, part: part, number: i + 1)
            }
            // A part being looked for, where it will be.
            if case .part(let join) = finding.landing, let what = finding.finding {
                MaskPendingPart(join: join, what: what)
            }
            HStack(spacing: 6) {
                ForEach(MaskPart.Join.allCases, id: \.self) { joinButton($0) }
            }
            .padding(.top, 6)
        }
        .padding(.leading, LayerRowMetric.words - 11).padding(.trailing, 10).padding(.bottom, 10)
    }

    private func joinButton(_ join: MaskPart.Join) -> some View {
        Button { tools.sources = tools.sources == .join(join) ? nil : .join(join) } label: {
            HStack(spacing: 5) {
                Image(systemName: MaskRules.symbol(join)).font(.system(size: 9.5, weight: .bold))
                Text(MaskRules.action(join)).font(Theme.Font.ui(12.5, .medium)).lineLimit(1)
            }
            .foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity).frame(height: 28)
            .background(Theme.field, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(PressStyle())
        .popover(isPresented: Binding(get: { tools.sources == .join(join) }, set: { if !$0, tools.sources == .join(join) { tools.sources = nil } }),
                 arrowEdge: .bottom) {
            MaskSourcePopover(session: session, join: join)
        }
        .accessibilityLabel(MaskRules.action(join))
        .accessibilityHint(L("Opens a menu"))
        .accessibilityIdentifier("layers.join.\(join.rawValue)")
    }
}

/// "+ 主体": the join, the part's glyph, its word, its eye, ×. A click makes it the part the picture's handles are for
/// (§5): a gradient's lights its tool, so its lines appear.
private struct MaskPartRow: View {
    let session: OpenFrameSession
    let layer: LocalLayer
    let part: MaskPart
    let number: Int
    @State private var hovering = false
    private var tools: MaskTools { .shared }

    var body: some View {
        let chosen = tools.chosenPart == part.id
        HStack(spacing: 8) {
            Image(systemName: MaskRules.symbol(part.join)).font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.dim)
                .frame(width: 14)
            MaskGlyph(symbol: MaskRules.symbol(part), size: 12).frame(width: 18)
            Text(MaskRules.word(part)).font(Theme.Font.ui(13, .medium)).foregroundStyle(Theme.text).lineLimit(1)
            Spacer(minLength: 8)
            Button { session.changePart(layer.id, part: part.id) { $0.on.toggle() } } label: {
                Image(systemName: part.on ? "eye" : "eye.slash").font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.secondaryText).frame(width: 24, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(part.on ? L("Hide") : L("Show"))
            .accessibilityIdentifier("layers.part.\(number).eye")
            Button { session.removePart(layer.id, part: part.id) } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.dim).frame(width: 22, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("Remove"))
            .accessibilityIdentifier("layers.part.\(number).remove")
        }
        .opacity(part.on ? 1 : Theme.disabledOpacity)
        .padding(.horizontal, 6)
        .frame(height: 30)
        .background(chosen ? Theme.field.opacity(0.75) : hovering ? Theme.field.opacity(0.4) : .clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { choose(!chosen) }
        .onHover { hovering = $0 }
        // "加，主体", on or off; a button, its actions 移除 and 显示 / 隐藏 (MASKS-SPEC §9).
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("\(MaskRules.word(part.join)), \(MaskRules.word(part))"))
        .accessibilityValue(part.on ? L("on") : L("off"))
        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default) { choose(!chosen) }
        .accessibilityAction(named: L("Remove")) { session.removePart(layer.id, part: part.id) }
        .accessibilityAction(named: part.on ? L("Hide") : L("Show")) { session.changePart(layer.id, part: part.id) { $0.on.toggle() } }
        .accessibilityIdentifier("layers.part.\(number)")
    }

    private func choose(_ on: Bool) {
        tools.chosenPart = on ? part.id : nil
        if on, part.kind == .linear { tools.light(.linear) } else if on, part.kind == .radial { tools.light(.radial) }
    }
}

/// A part's place while it is looked for.
private struct MaskPendingPart: View {
    let join: MaskPart.Join
    let what: MaskFinding.What
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: MaskRules.symbol(join)).font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.dim).frame(width: 14)
            ProgressView().controlSize(.mini).frame(width: 18)
            Text(L("Finding")).font(Theme.Font.ui(13, .medium)).foregroundStyle(Theme.dim).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).frame(height: 30)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("layers.part.pending")
    }
}

/// A mask's place while it is looked for: where the newest will be, over the rows.
struct MaskPendingRow: View {
    var body: some View {
        HStack(spacing: 11) {
            ZStack { Color.black; ProgressView().controlSize(.mini) }
                .frame(width: LayerRowMetric.thumbnail.width, height: LayerRowMetric.thumbnail.height)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(L("Finding")).font(Theme.Font.ui(13.5, .medium)).foregroundStyle(Theme.dim).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(height: LayerRowMetric.height)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("layers.row.pending")
    }
}

/// The list a mask is chosen from, in its popover.
struct MaskSourcePopover: View {
    let session: OpenFrameSession
    var join: MaskPart.Join? = nil

    var body: some View {
        MaskSourceList(session: session, join: join, close: { MaskTools.shared.sources = nil })
            .frame(width: 230)
            .background(Theme.popover)
            .presentationCompactAdaptation(.popover)
            .onDisappear { MaskFinding.shared.peopleOpen = false }
    }
}
