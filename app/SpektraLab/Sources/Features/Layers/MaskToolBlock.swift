//  MaskToolBlock.swift — the tool in the hand, on the 蒙版 page (方案 A, 2026-12-26, drawing A-2's 6; design/masks/MASKS-SPEC.md
//  §4.3, §6.2): 画 | 擦掉, 画好了 with Esc beside it, and a brush's 大小 · 硬度 · 流量 as the page's own sliders. Before, they
//  were behind a pill that opened a popover, and nothing said how to stop.

import SwiftUI

struct MaskToolBlock: View {
    let session: OpenFrameSession
    let tool: MaskTool
    /// The photograph's long edge: 大小 is said in its own pixels.
    let longEdge: Int
    /// A mask is picked: the tool draws into it. Without one, its first stroke or drag makes one.
    let picked: Bool
    private var tools: MaskTools { .shared }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                if picked, tool.isBrush, tools.join == nil {
                    SegmentedSwitch(options: [MaskTool.brush, .eraser], selection: Binding(get: { tool }, set: { tools.light($0) }),
                                    title: { $0 == .brush ? L("Paint") : L("Erase", as: "a mask's brush") }, segmentWidth: 62, track: Theme.card)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(tool.title)
                        .accessibilityAdjustableAction { _ in tools.light(tool.other) }
                        .accessibilityIdentifier("layers.tool.side")
                } else {
                    Text(MaskRules.title(tool, join: tools.join ?? tool.join)).font(Theme.Font.ui(13.5, .semibold))
                        .foregroundStyle(Theme.text).lineLimit(1)
                        .padding(.leading, 2)
                        .accessibilityIdentifier("layers.tool.name")
                }
                Spacer(minLength: 8)
                LayerKeyCap("Esc")
                Button { tools.putDown() } label: {
                    Text(L("Done", as: "drawing a mask")).font(Theme.Font.ui(13, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                        .padding(.horizontal, 14).frame(height: 28).background(Theme.field, in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(PressStyle())
                .accessibilityIdentifier("layers.tool.done")
            }
            .padding(.horizontal, 14)
            .frame(height: 46)
            if !picked {
                Text(tool.isBrush ? L("Paint on the photo.") : L("Drag on the photo."))
                    .font(Theme.Font.ui(12.5, .medium)).foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 8)
                    .accessibilityIdentifier("layers.tool.hint")
            }
            if tool.isBrush { sliders }
        }
        .padding(.bottom, tool.isBrush ? 6 : 0)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("layers.tool")
    }

    /// 大小 is the brush's diameter in the photograph's own pixels (a share of its long edge, so the same brush at every
    /// zoom); 硬度 where the edge begins to fall, 流量 what one pass leaves (RFC-052 §4.1), both 0–100.
    @ViewBuilder private var sliders: some View {
        let s = tools.settings(tool)
        let maxPixels = Double(BrushSettings(radius: BrushSettings.radiusRange.upperBound).sizePixels(longEdge: longEdge))
        VStack(spacing: 2) {
            ValueSlider(title: L("Size", as: "a brush's"),
                        value: Binding(get: { Double(s.sizePixels(longEdge: longEdge)) },
                                       set: { px in var n = tools.settings(tool); n.radius = BrushSettings.radius(pixels: px, longEdge: longEdge); tools.setSettings(tool, n) }),
                        range: 1...max(maxPixels, 2), rest: Double(BrushSettings().sizePixels(longEdge: longEdge)), step: 1,
                        text: { "\(Int($0.rounded()))" }, showsRest: false)
                .accessibilityIdentifier("mask.brush.size")
            ValueSlider(title: L("Hardness"),
                        value: Binding(get: { (s.hardness * 100).rounded() },
                                       set: { v in var n = tools.settings(tool); n.hardness = v / 100; tools.setSettings(tool, n) }),
                        range: 0...100, rest: 50, step: 1, text: { "\(Int($0.rounded()))" }, showsRest: false)
                .accessibilityIdentifier("mask.brush.hardness")
            ValueSlider(title: L("Flow"),
                        value: Binding(get: { (s.flow * 100).rounded() },
                                       set: { v in var n = tools.settings(tool); n.flow = v / 100; tools.setSettings(tool, n) }),
                        range: 1...100, rest: 100, step: 1, text: { "\(Int($0.rounded()))" }, showsRest: false)
                .accessibilityIdentifier("mask.brush.flow")
        }
        .padding(.horizontal, 16)
    }
}
