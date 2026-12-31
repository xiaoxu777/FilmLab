//  MaskPage.swift — the picked mask's controls, under the rows on the 蒙版 page, the same in 冲洗 and 二级调色 (方案 A,
//  2026-12-26, drawings A-1's 3 and A-2's 5; design/masks/MASKS-SPEC.md §5).
//
//  Its name, with a reset; the geometry's mark where it wears it (镜头校正, MASKS-SPEC §6.5) with 重新查找 (a found mask) and
//  保持现状, or a found mask's file missing; 调整在 冲洗前 | 冲洗后; the stage's sliders in one run — 冲洗前's 曝光, 色温, 色调,
//  or 冲洗后's from Edit's six scalar tools (gap G4), in the order the user set there; then what is the mask's own:
//  不透明度, 羽化, 反相. Before, these were three folding sections and two popovers in two places.
//
//  A switch of the stage acts at once (the mask, the name, the opacity and the eye stay, the other stage's adjustments
//  start from zero), and where the old ones were not zero a line says so with 撤销, gone with the next change
//  (`OpenFrameSession.stageNotice`).
//
//  A slider here does not commit per tick (`OpenFrameSession.moveLayer`): a 冲洗后 mask follows the pointer in Edit's
//  pass with nothing developed, a 冲洗前 one develops at the live tier when the pointer rests.

import SwiftUI

struct MaskAdjustments: View {
    let session: OpenFrameSession
    let layer: LocalLayer

    var body: some View {
        VStack(spacing: 0) {
            title
            markNotice
            stageRow
            if session.stageNotice == layer.id { notice }
            VStack(spacing: 2) {
                if layer.stage == .finished { finishedSliders } else { sceneSliders }
            }
            .padding(.horizontal, 16)
            FoldRule().padding(.horizontal, 14).padding(.vertical, 8)
            own
        }
        .onDisappear { session.endedLayer(); MaskTools.shared.endRefining() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("layers.page")
    }

    // MARK: its name and its stage

    private var title: some View {
        let zero = layer.stage == .scene ? (layer.scene?.isZero ?? true) : (layer.finished?.isZero ?? true)
        return HStack(spacing: 8) {
            Text(layer.name).font(Theme.Font.ui(15, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Button { session.resetLayerAdjustments(layer.id) } label: {
                Image(systemName: "arrow.counterclockwise").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.text)
                    .frame(width: 24, height: 24).background(Theme.card, in: Circle()).contentShape(Circle())
            }
            .buttonStyle(PressStyle())
            .opacity(zero ? Theme.disabledOpacity : 1)
            .disabled(zero)
            .help(L("Reset"))
            .accessibilityLabel(L("Reset"))
            .accessibilityIdentifier("layers.page.adjust.reset")
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
        .padding(.top, 4)
    }

    private var stageRow: some View {
        HStack(spacing: 8) {
            Text(L("Adjust it")).font(Theme.Font.ui(13.5, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
            Spacer(minLength: 8)
            SegmentedSwitch(options: [LayerStage.scene, .finished],
                            selection: Binding(get: { layer.stage }, set: { session.switchStage(layer.id, to: $0) }),
                            title: MaskRules.word, segmentWidth: 84, track: Theme.card)
                .help(MaskRules.note(layer.stage))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L("Adjust it"))
                .accessibilityValue(MaskRules.word(layer.stage))
                .accessibilityHint(MaskRules.note(layer.stage))
                .accessibilityAdjustableAction { _ in session.switchStage(layer.id, to: layer.stage == .scene ? .finished : .scene) }
                .accessibilityIdentifier("layers.page.stage")
        }
        .padding(.horizontal, 16)
        .frame(height: 38)
    }

    /// "调整已从零开始。" with 撤销 (drawing 11).
    private var notice: some View {
        HStack(spacing: 8) {
            Text(L("Its adjustments start again from zero.")).font(Theme.Font.ui(12.5, .medium)).foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button { session.undo() } label: {
                Text(L("Undo")).font(Theme.Font.ui(12.5, .semibold)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 12).frame(height: 26).background(Theme.field, in: Capsule())
            }
            .buttonStyle(PressStyle())
            .accessibilityIdentifier("layers.page.undo")
        }
        .padding(.horizontal, 16).padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    /// Under the name where the row wears the mark (MASKS-SPEC §6.5, drawing 14): a found mask whose file
    /// is missing (the develop of this layer fails rather than drawing the picture without it, so it is said here), or
    /// 镜头校正 switched since the mask was made. 重新查找 for a found mask; 保持现状 for any (the geometry's only).
    /// Either clears the mark; nothing moves silently.
    @ViewBuilder private var markNotice: some View {
        let finding = MaskFinding.shared
        let missing = finding.missing[layer.id] != nil
        let moved = LayerRules.isMarked(layer, lensCorrection: session.edit.decode.lensCorrection, lensWord: session.lensWord)
        let hasFound = layer.parts.contains { $0.kind == .found }
        if missing || moved {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accent)
                    Text(missing ? L("This mask’s picture is missing.") : L("Lens correction changed: the mask may have moved."))
                        .font(Theme.Font.ui(12.5, .medium)).foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("layers.page.mark")
                HStack(spacing: 8) {
                    if hasFound {
                        noticeButton(finding.finding != nil ? L("Finding") : L("Find Again"), symbol: "arrow.clockwise",
                                     id: "layers.page.find-again", busy: finding.finding != nil) {
                            finding.findAgain(layer.id, session: session)
                        }
                    }
                    if moved, !missing {
                        noticeButton(L("Keep As It Is"), symbol: nil, id: "layers.page.keep") { finding.keepAsIs(layer.id, session: session) }
                    }
                }
                .padding(.leading, 17)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.top, 2).padding(.bottom, 8)
        }
    }

    private func noticeButton(_ word: String, symbol: String?, id: String, busy: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if busy { ProgressView().controlSize(.mini) }
                else if let symbol { Image(systemName: symbol).font(.system(size: 10, weight: .semibold)) }
                Text(word).font(Theme.Font.ui(12.5, .semibold)).lineLimit(1)
            }
            .foregroundStyle(Theme.text).padding(.horizontal, 12).frame(height: 26)
            .background(Theme.field, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .disabled(busy)
        .accessibilityLabel(word)
        .accessibilityIdentifier(id)
    }

    // MARK: its stage's sliders

    /// 冲洗前: 曝光 (−4…+4 EV, the grey track), 色温, 色调 (the tinted tracks).
    private var sceneSliders: some View {
        ForEach(MaskRules.SceneControl.allCases) { c in
            let track: Layer2Control = c == .exposure ? .exposure : c == .temperature ? .temperature : .tint
            ValueSlider(title: c.title, value: Binding(
                            get: { layer.scene?[keyPath: c.keyPath] ?? 0 },
                            set: { v in session.moveLayer(layer.id) { l in
                                var d = l.scene ?? SceneDeltas(); d[keyPath: c.keyPath] = v; l.scene = d } }),
                        range: c.range, rest: 0, text: c.text, track: track.track, detentAtRest: true,
                        onEditingChanged: { $0 ? session.beganLayer() : session.endedLayer() })
                .accessibilityIdentifier("layers.page.scene.\(c.rawValue)")
        }
    }

    /// 冲洗后: the sliders of Edit's six scalar tools, tool by tool in Edit's own order (`AdjustLayout`), all in view.
    private var finishedSliders: some View {
        ForEach(AdjustLayout.shared.order.filter { MaskRules.finishedTools.contains($0.rawValue) }) { tool in
            ForEach(tool.controls) { finishedSlider($0, tool: tool) }
        }
    }

    @ViewBuilder private func finishedSlider(_ control: Layer2Control, tool: AdjustTool) -> some View {
        if MaskRules.finishedKeyPath(control) != nil {
            EditSlider(title: control.title(in: tool), value: Binding(
                get: { layer.finished.flatMap { MaskRules.finished(control, in: $0) } ?? 0 },
                set: { v in session.moveLayer(layer.id) { l in var d = l.finished ?? FinishedDeltas(); MaskRules.setFinished(control, v, in: &d); l.finished = d } }),
                range: control.range, rest: control.rest,
                text: { control.text($0) + (control == .exposure ? " EV" : "") },
                track: control.track, detentAtRest: true,
                editing: { $0 ? session.beganLayer() : session.endedLayer() })
            .accessibilityIdentifier("layers.page.finished.slider.\(control.rawValue)")
        }
    }

    // MARK: the mask's own

    @ViewBuilder private var own: some View {
        VStack(spacing: 2) {
            ValueSlider(title: L("Opacity"),
                        value: Binding(get: { (layer.opacity * 100).rounded() },
                                       set: { v in session.moveLayer(layer.id) { $0.opacity = (v / 100).clamped(to: 0...1) } }),
                        range: 0...100, rest: 100, step: 1, text: { "\(Int($0.rounded())) %" }, showsRest: false,
                        onEditingChanged: { $0 ? session.beganLayer() : session.endedLayer() })
                .accessibilityIdentifier("layers.opacity")
            // While it is dragged the mask alone is on the picture (drawing 09): an edge is seen on black, not on red.
            ValueSlider(title: L("Feather"),
                        value: Binding(get: { (layer.feather * 1000).rounded() },
                                       set: { v in session.moveLayer(layer.id) { $0.feather = (v / 1000).clamped(to: 0...MaskRules.maxFeather) } }),
                        range: 0...(MaskRules.maxFeather * 1000), rest: 0, step: 1, text: { MaskRules.featherText($0 / 1000) }, showsRest: false,
                        onEditingChanged: { down in
                            if down { session.beganLayer(); MaskTools.shared.beginRefining() }
                            else { session.endedLayer(); MaskTools.shared.endRefining() }
                        })
                .accessibilityIdentifier("layers.feather")
        }
        .padding(.horizontal, 16)
        let invert = Binding(get: { layer.invert }, set: { session.setLayerInverted(layer.id, $0) })
        HStack {
            Text(L("Invert")).font(Theme.Font.ui(13.5, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
            Spacer(minLength: 8)
            SpkToggle(isOn: invert, size: .compact)
                .accessibilityLabel(L("Invert"))
                .accessibilityIdentifier("layers.page.invert")
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
        .switchRow(invert)
    }
}
