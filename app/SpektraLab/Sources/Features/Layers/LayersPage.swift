//  LayersPage.swift — the 蒙版 page: what the column is while a photograph's masks, or a pair's or a double's pictures, are
//  being worked on (方案 A, the owner's pick 2026-12-26; drawings A-1 and A-2). The bar that leads back is over it
//  (`LayersBackBar`), so nothing here has to.
//
//  A photograph with no mask: what one can be made from (`MaskSourceList`). With some: 新建蒙版, the masks with the newest on
//  top and the picked one's parts folded in under it, 显示蒙版, and then the picked mask's controls — the tool in the hand
//  first, as it is what the pointer does now (`MaskToolBlock`), then its adjustments (`MaskAdjustments`). A pair and a
//  double: their pictures' rows, then the picked picture's controls.
//
//  Which page it is, and what is picked when it opens, is `LayerRules`' and `LayersStage`'s.

import SwiftUI

struct LayersPage: View {
    let session: OpenFrameSession
    let frame: LibraryFrame
    /// In 二级调色: a picture has nothing of its own there.
    let grading: Bool

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.vertical) {
                Group {
                    if session.layerPiece.isSingle {
                        MaskLayersPage(session: session, source: frame.originalSize)
                    } else {
                        VStack(spacing: 0) {
                            LayerPictureRows(session: session, frame: frame)
                            FoldRule()
                            if grading {
                                LayerStandsDown(name: LayerRules.name(of: session.layerPick, in: LayerRules.rows(session.layerPiece, has: { _ in true })))
                            } else {
                                LayerPictureColumn(session: session, frame: frame, pick: session.layerPick)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
                .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
            .task { await FilmLabSectionChecks.focus(in: reader) }
        }
    }
}

/// A photograph's masks.
private struct MaskLayersPage: View {
    let session: OpenFrameSession
    /// The photograph's own size: the masks' thumbnails, and what a brush's size is said in.
    let source: PixelSize
    private var tools: MaskTools { .shared }
    private var finding: MaskFinding { .shared }

    var body: some View {
        let layers = session.chromeMaskLayers
        let rows = LayerRules.maskRows(layers, lensCorrection: session.edit.decode.lensCorrection, lensWord: session.lensWord)
        let picked = session.chromeMaskLayer
        VStack(spacing: 0) {
            if rows.isEmpty {
                if let tool = tools.lit {
                    MaskToolBlock(session: session, tool: tool, longEdge: longEdge, picked: false).padding(.top, 4)
                } else {
                    Text(L("New Mask")).font(Theme.Font.ui(15, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                        .padding(.horizontal, 16).padding(.top, 4)
                        .accessibilityAddTraits(.isHeader)
                    MaskSourceList(session: session)
                }
                note
            } else {
                VStack(spacing: 2) {
                    MaskAddRow(session: session)
                    if finding.finding != nil, finding.landing == .mask { MaskPendingRow() }
                    ForEach(rows) { row in
                        if let id = row.pick.maskID, let layer = layers?[id] {
                            MaskEntry(session: session, row: row, layer: layer, picked: picked?.id == id, source: source)
                        }
                    }
                }
                .padding(.top, 4).padding(.bottom, 4)
                note
                if picked != nil { showRow }
                if let tool = tools.lit {
                    FoldRule()
                    MaskToolBlock(session: session, tool: tool, longEdge: longEdge, picked: picked != nil)
                }
                if let picked {
                    FoldRule()
                    MaskAdjustments(session: session, layer: picked)
                }
            }
        }
        .filmLabFoldAnimation(value: motion(rows, picked: picked?.id))
        .filmLabFoldAnimation(value: finding.peopleOpen)
        // A tool put down with nothing drawn: the mask the page was on before (`LayersStage.rest`).
        .onChange(of: tools.lit) { _, lit in if lit == nil { LayersStage.shared.rest(session) } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("layers.masks")
    }

    /// What the rows move with: a mask made, removed or picked, a part joined, a tool taken up. Never a slider's value.
    private struct Motion: Equatable { var rows: [LayerPick]; var picked: UUID?; var parts: [UUID]; var tool: MaskTool?; var finding: Bool }
    private func motion(_ rows: [LayerRow], picked: UUID?) -> Motion {
        Motion(rows: rows.map(\.pick), picked: picked, parts: session.chromeMaskLayer?.parts.map(\.id) ?? [], tool: tools.lit,
               finding: finding.finding != nil)
    }

    private var longEdge: Int { source.longEdge }

    /// What finding said, or why one more mask cannot be made.
    @ViewBuilder private var note: some View {
        if let words = session.maskNote {
            Text(words).font(Theme.Font.ui(12.5, .medium)).foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 8)
                .accessibilityIdentifier("layers.note")
        }
    }

    /// 显示蒙版, `M`: the red overlay held on the picture; its dot is the overlay's own red.
    private var showRow: some View {
        let on = Binding(get: { tools.held }, set: { tools.alone = false; tools.held = $0 })
        return HStack(spacing: 8) {
            Circle().fill(Color(red: MaskOverlay.red.r, green: MaskOverlay.red.g, blue: MaskOverlay.red.b)).frame(width: 10, height: 10)
            Text(L("Show Mask")).font(Theme.Font.ui(13.5, .medium)).foregroundStyle(Theme.text).lineLimit(1)
            LayerKeyCap("M")
            Spacer(minLength: 8)
            SpkToggle(isOn: on, size: .compact)
                .accessibilityLabel(L("Show Mask"))
                .accessibilityIdentifier("mask.overlay")
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
        .switchRow(on)
    }
}

/// A mask, and under the picked one what it is made of, on one ground.
private struct MaskEntry: View {
    let session: OpenFrameSession
    let row: LayerRow
    let layer: LocalLayer
    let picked: Bool
    let source: PixelSize
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            MaskLayerRowView(row: row, layer: layer, picked: picked, source: source, session: session)
            FilmLabFoldBody(open: picked) { MaskParts(session: session, layer: layer) }
        }
        .modifier(LayerRowGround(picked: picked, hovering: hovering))
        .onHover { hovering = $0 }
    }
}

/// ＋ 新建蒙版: the same list as a photograph with none has, in a popover under it.
private struct MaskAddRow: View {
    let session: OpenFrameSession
    @State private var hovering = false
    private var tools: MaskTools { .shared }

    var body: some View {
        Button { tools.sources = tools.sources == .new ? nil : .new } label: {
            HStack(spacing: 11) {
                Image(systemName: "plus").font(.system(size: 13, weight: .semibold)).frame(width: LayerRowMetric.thumbnail.width)
                Text(L("New Mask")).font(Theme.Font.ui(13.5, .semibold)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 10).frame(height: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(LayerRowGround(picked: false, hovering: hovering || tools.sources == .new))
        .onHover { hovering = $0 }
        .popover(isPresented: Binding(get: { tools.sources == .new }, set: { if !$0, tools.sources == .new { tools.sources = nil } }),
                 attachmentAnchor: .point(UnitPoint(x: 0.3, y: 1)), arrowEdge: .bottom) {
            MaskSourcePopover(session: session)
        }
        .accessibilityLabel(L("New Mask"))
        .accessibilityHint(L("Opens a menu"))
        .accessibilityIdentifier("layers.new")
    }
}
