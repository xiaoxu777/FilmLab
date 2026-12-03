//  FilmLabPersonalizeEdgeRoll.swift — 普通版's 齿孔颜色 and 边缘数字, in 个性化 › 片边 (round 9, items 7 and 8).
//
//  The owner, 2026-12-03: "个性化界面普通模式下也应该可以修改齿孔的颜色" and "普通模式的片边也应该可以自定义边缘的数字，
//  这个数字要合理，符合一卷胶片实际可以拍出来的胶片数量". 专业版 has both in 更多细节 (the Holes and Body panels,
//  `EdgeStepPanel`); 普通版 gets them here, large and plain, in one card under 换一台相机:
//  - **齿孔颜色**: two big swatches, 白 (the scanner's light through the holes) and 黑 (a black backing), shown only
//    where the film has holes (`FilmEdgeOptions.holes`).
//  - **边缘数字**: 自动, or a number the roll can carry (`FilmEdgeFormat.rollFrames`: 135 1–36, 6×6 1–12, …), with − and +
//    and a field to type it. A number the roll cannot carry is not taken: the line under it says the range.
//    Greyed with the reason where the edge prints no number (`FilmEdgeOptions.frameNumberReason`).

import SwiftUI

struct FilmLabEdgeRollCard: View {
    let session: OpenFrameSession
    /// What is drawn (the column's captured edit, or the session's while not frozen).
    let edit: FrameEdit

    @State private var typed = ""
    @State private var refused = false
    @FocusState private var typing: Bool

    private var edge: FilmEdgeSettings { edit.filmEdge }
    private var numbering: FilmEdgeSettings.Roll { edge.roll(stockID: edit.params.filmStock) }
    private var roll: ClosedRange<Int>? { numbering.range }
    private var numberReason: String? { FilmEdgeOptions.frameNumberReason(edge, stockID: edit.params.filmStock) }
    private var numbered: Bool { numberReason == nil && roll != nil }
    private var number: Int { numbering.position(edge) }
    @State private var typedFrom: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if FilmEdgeOptions.holes(edge) { holes }
            numberRow
        }
        .padding(.horizontal, 12).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card.opacity(0.55), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filmlab.personalize.edge.roll")
        .id("filmlab.personalize.edge.roll")
    }

    // MARK: 齿孔颜色

    private var holes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Hole colour")).font(Theme.Font.ui(13, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
            ChipFlow(spacing: 10, lineSpacing: 10) {
                ForEach(FilmEdgeHoles.allCases) { h in swatch(h) }
                if EngineFeatures.offers(.holesColour) {
                    tintSwatch(Self.warm, title: L("Warm light"), id: "warm")
                    custom
                }
            }
        }
    }

    // MARK: a colour of one's own (an engine with `overscan_holes_rgb`)

    /// A light table's warm white: the one tint most scans of real strips show.
    static let warm = "#F3DCAE"
    private var tint: String? { edge.holesTint }
    private var customOn: Bool { tint != nil && tint != Self.warm }

    private func setTint(_ hex: String?) {
        guard session.edit.filmEdge.holesTint != hex else { return }
        withAnimation(.easeOut(duration: 0.18)) {
            session.change {
                $0.filmEdge.holesTint = hex
                // A light colour is seen as light through the holes; the engine decides from the tint itself.
                if hex != nil { $0.filmEdge.holes = .white }
            }
        }
    }

    private func swatchFace(fill: Color, title: String, on: Bool) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(fill)
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.dim.opacity(0.5), lineWidth: 1))
                .frame(width: 18, height: 24)
            Text(title).font(Theme.Font.ui(13, .medium)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
        }
        .padding(.horizontal, 12).frame(height: 40)
        .frame(minWidth: 76)
        .background(on ? Theme.card : Theme.card.opacity(0.4), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            if on { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.selectionFrame, lineWidth: 2) }
        }
        .contentShape(Rectangle())
    }

    private func tintSwatch(_ hex: String, title: String, id: String) -> some View {
        let on = tint == hex
        return Button { setTint(hex) } label: { swatchFace(fill: Color(hexString: hex), title: title, on: on) }
            .buttonStyle(PressStyle())
            .accessibilityLabel(L("Hole colour") + ", " + title)
            .accessibilityAddTraits(on ? .isSelected : [])
            .accessibilityIdentifier("filmlab.personalize.edge.holes." + id)
    }

    /// 自定义: the system colour well, its colour shown in the hole.
    private var custom: some View {
        let shown = customOn ? Color(hexString: tint ?? "#FFFFFF") : Color(hexString: "#9DB8D9")
        return HStack(spacing: 10) {
            ColorPicker(selection: Binding(get: { shown }, set: { setTint(Self.hex($0)) }), supportsOpacity: false) {
                EmptyView()
            }
            .labelsHidden()
            // The well at its own width: a fixed frame let it spill over the word beside it.
            .fixedSize()
            Text(L("Custom")).font(Theme.Font.ui(13, .medium)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
        }
        .padding(.horizontal, 12).frame(height: 40)
        .frame(minWidth: 76)
        .background(customOn ? Theme.card : Theme.card.opacity(0.4), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            if customOn { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.selectionFrame, lineWidth: 2) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Hole colour") + ", " + L("Custom"))
        .accessibilityIdentifier("filmlab.personalize.edge.holes.custom")
    }

    /// The colour as sRGB #RRGGBB (out-of-gamut values clipped to sRGB).
    static func hex(_ color: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        let srgb = UIColor(color).cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)
        if let c = srgb?.components, c.count >= 3 { r = c[0]; g = c[1]; b = c[2] } else { UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) }
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }

    private func swatch(_ h: FilmEdgeHoles) -> some View {
        let on = edge.holes == h && edge.holesTint == nil
        return Button {
            guard session.edit.filmEdge.holes != h || session.edit.filmEdge.holesTint != nil else { return }
            withAnimation(.easeOut(duration: 0.18)) { session.change { $0.filmEdge.holes = h; $0.filmEdge.holesTint = nil } }
        } label: {
            HStack(spacing: 8) {
                // A hole as the strip shows it: a rounded rectangle of that light.
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(h == .white ? Color.white : Color.black)
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.dim.opacity(0.5), lineWidth: 1))
                    .frame(width: 18, height: 24)
                Text(h.label).font(Theme.Font.ui(13, .medium)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 12).frame(height: 40)
            .frame(minWidth: 76)
            .background(on ? Theme.card : Theme.card.opacity(0.4), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                if on { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.selectionFrame, lineWidth: 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help(h.label)
        .accessibilityLabel(L("Hole colour") + ", " + h.label)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("filmlab.personalize.edge.holes." + h.rawValue)
    }

    // MARK: 边缘数字

    private var numberRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Edge number")).font(Theme.Font.ui(13, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
            ChipFlow(spacing: 8, lineSpacing: 8) {
                autoChip
                stepper
            }
            .rowEnabled(numbered)
            Text(note)
                .font(Theme.Font.ui(11.5)).foregroundStyle(refused ? Theme.text : Theme.dim)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                .animation(.easeOut(duration: 0.18), value: refused)
        }
    }

    private var note: String {
        if let numberReason { return numberReason }
        guard let roll else { return "" }
        let range = numbering.lettered ? "1–36A" : "\(roll.lowerBound)–\(roll.upperBound)"
        if refused { return L("This roll only has \(range).") }
        return numbering.lettered ? L("\(range). Half frame: two pictures per number.") : L("This roll: \(range).")
    }

    private var autoChip: some View {
        let on = edge.frameNumber == 0
        return Button { set(0) } label: {
            Text(L("Auto")).font(Theme.Font.ui(13, .medium)).foregroundStyle(Theme.text).lineLimit(1).fixedSize()
                .padding(.horizontal, 14).frame(height: 34)
                .background(on ? Theme.card : Theme.card.opacity(0.4), in: Capsule())
                .overlay { if on { Capsule().strokeBorder(Theme.selectionFrame, lineWidth: 2) } }
                .contentShape(Capsule())
        }
        .buttonStyle(PressStyle())
        .disabled(!numbered)
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("filmlab.personalize.edge.number.auto")
    }

    private var stepper: some View {
        let lo = roll?.lowerBound ?? 1, hi = roll?.upperBound ?? 1
        let manual = edge.frameNumber > 0
        let aboveRoll = edge.frameNumber > FilmEdgeSettings.kept(edge.frameNumber, on: edge.format)
        return HStack(spacing: 6) {
            stepButton("minus", enabled: numbered && (!manual || number > lo)) { set(manual && !aboveRoll ? number - 1 : hi) }
                .accessibilityIdentifier("filmlab.personalize.edge.number.minus")
            TextField("", text: Binding(get: { typed }, set: {
                if typedFrom == nil { typedFrom = numbering.text(edge) }
                typed = $0
            }), prompt: Text(manual ? numbering.text(edge) : "–"))
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .font(Theme.Font.ui(15, .semibold).monospacedDigit())
                .foregroundStyle(Theme.text)
                .frame(width: 44, height: 34)
                .background(manual ? Theme.card : Theme.card.opacity(0.4), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    if manual || typing { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.selectionFrame, lineWidth: 2) }
                }
                .focused($typing)
                .onSubmit(commit)
                .onChange(of: typing) { _, now in if !now { commit() } }
                .disabled(!numbered)
                .accessibilityLabel(L("Edge number"))
                .accessibilityValue(manual ? numbering.text(edge) : L("Auto"))
                .accessibilityIdentifier("filmlab.personalize.edge.number.field")
            stepButton("plus", enabled: numbered && (!manual || number < hi)) { set(manual ? number + 1 : lo) }
                .accessibilityIdentifier("filmlab.personalize.edge.number.plus")
        }
        .onAppear { typed = numbering.text(edge); typedFrom = nil }
        .onChange(of: numbering.text(edge)) { _, saved in typed = saved; typedFrom = nil }
        .onChange(of: session.frame?.id) { _, _ in typed = numbering.text(edge); typedFrom = nil }
    }

    private func stepButton(_ symbol: String, enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                .frame(width: 34, height: 34)
                .background(Theme.card, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    /// A typed number: taken when the roll carries it; otherwise the field goes back and the line says the range.
    private func commit() {
        let text = typed.trimmingCharacters(in: .whitespaces)
        guard let previous = typedFrom else { return }
        typedFrom = nil
        guard text != previous, !text.isEmpty else { typed = numbering.text(edge); return }
        if let position = numbering.position(for: text) {
            set(position)
        } else {
            refused = true
            typed = numbering.text(edge)
            Task { try? await Task.sleep(for: .seconds(2.5)); refused = false }
        }
    }

    private func set(_ n: Int) {
        refused = false
        typedFrom = nil
        var next = session.edit.filmEdge
        numbering.set(n, on: &next)
        typed = numbering.text(next)
        guard next != session.edit.filmEdge else { return }
        withAnimation(.easeOut(duration: 0.18)) { session.change { numbering.set(n, on: &$0.filmEdge) } }
    }
}
