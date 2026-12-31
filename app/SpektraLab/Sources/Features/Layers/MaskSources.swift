//  MaskSources.swift — what a mask can be made from, as one list of names (方案 A, 2026-12-26; design/masks/MASKS-SPEC.md
//  §4.3, §6.4, §7): 主体 · 天空 · 背景 · 人 found in the photograph, 画笔 · 线性渐变 · 径向渐变 drawn by hand, 空白蒙版.
//
//  One list in three places: the page itself while a photograph has no mask, under 新建蒙版 once it has some, and under the
//  picked mask's 添加 · 减去 · 相交, where what is chosen joins that mask (`join`). A found mask lands by itself
//  (`MaskFinding`); a drawn one lights its tool. Before, the same things were four chips, four icons with no names, and
//  a menu that asked for the join first.

import SwiftUI

struct MaskSourceList: View {
    let session: OpenFrameSession
    /// Nil: a new mask. Else what is chosen joins the picked one.
    var join: MaskPart.Join? = nil
    var close: () -> Void = {}
    private var finding: MaskFinding { .shared }

    var body: some View {
        VStack(spacing: 0) {
            group(L("Automatic", as: "making a mask"))
            found(.subject, L("Subject"))
            found(.sky, L("Sky"))
            found(.background, L("Background"))
            MaskSourceRow(L("People"), symbol: MaskFinding.What.people.symbol, busy: finding.finding == .people, open: finding.peopleOpen,
                          enabled: enabled(.people), id: id("people")) {
                if finding.peopleOpen { finding.peopleOpen = false; finding.hovered = nil } else { finding.openPeople(session) }
            }
            FilmLabFoldBody(open: finding.peopleOpen) { MaskPeopleRows(session: session, join: join, close: close) }
            group(L("Drawn by Hand"))
            drawn(.brush, key: join == nil ? "B" : nil)
            drawn(.linear)
            drawn(.radial)
            if join == nil {
                FoldRule().padding(.horizontal, 14).padding(.vertical, 6)
                MaskSourceRow(L("Empty Mask"), symbol: "square.dashed", id: id("empty")) { close(); session.makeLayer() }
            }
        }
        .padding(.bottom, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("layers.sources")
        .onDisappear { finding.hovered = nil }
    }

    private func id(_ word: String) -> String { join == nil ? "layers.new.\(word)" : "layers.join.\(word)" }

    /// One find at a time; one this Mac cannot do says so.
    private func enabled(_ what: MaskFinding.What) -> MaskSourceRow.Enabled {
        finding.unavailable[what.request] != nil ? .never : finding.finding == nil || finding.finding == what ? .yes : .waits
    }

    private func group(_ name: String) -> some View {
        Text(name).font(Theme.Font.ui(12, .medium)).foregroundStyle(Theme.dim).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 18).padding(.top, 10).padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }

    private func found(_ what: MaskFinding.What, _ word: String) -> some View {
        MaskSourceRow(word, symbol: what.symbol, busy: finding.finding == what, enabled: enabled(what), id: id(what.rawValue)) {
            guard finding.finding == nil else { return }
            close()
            finding.find(what, session: session, join: join)
        }
    }

    private func drawn(_ tool: MaskTool, key: String? = nil) -> some View {
        MaskSourceRow(tool.title, symbol: tool.symbol, key: key, id: id(tool.rawValue)) {
            close()
            guard let join else { LayersStage.shared.begin(tool, on: session); return }
            MaskTools.shared.light(tool)
            MaskTools.shared.join = join == tool.join ? nil : join
        }
    }
}

/// One name of the list, the whole row to press: its glyph (a spinner while it looks), its word, a key, 人's chevron.
struct MaskSourceRow: View {
    enum Enabled { case yes, waits, never }
    let word: String
    let symbol: String
    var key: String?
    var busy: Bool
    /// Nil: a row that unfolds nothing.
    var open: Bool?
    var enabled: Enabled
    let id: String
    let action: () -> Void

    init(_ word: String, symbol: String, key: String? = nil, busy: Bool = false, open: Bool? = nil, enabled: Enabled = .yes, id: String,
         action: @escaping () -> Void) {
        self.word = word; self.symbol = symbol; self.key = key; self.busy = busy; self.open = open; self.enabled = enabled
        self.id = id; self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Group {
                    if busy { ProgressView().controlSize(.mini) } else { MaskGlyph(symbol: symbol, size: 13, color: Theme.text) }
                }
                .frame(width: 20)
                Text(word).font(Theme.Font.ui(13.5, .medium)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 8)
                if busy { Text(L("Finding")).font(Theme.Font.ui(12, .medium)).foregroundStyle(Theme.dim).lineLimit(1) }
                if let key { LayerKeyCap(key) }
                if let open {
                    FilmLabFoldChevron(open: open).font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.dim)
                }
            }
            .padding(.horizontal, 12).frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(MaskMenuItemStyle())
        .padding(.horizontal, 6)
        .disabled(enabled != .yes)
        .opacity(enabled == .never ? Theme.disabledOpacity : 1)
        .help(enabled == .never ? L("not available on this Mac") : "")
        .accessibilityLabel(word)
        .accessibilityValue(busy ? L("Finding") : "")
        .accessibilityHint(enabled == .never ? L("not available on this Mac") : "")
        .accessibilityIdentifier(id)
    }
}

/// A list row's hover and press.
struct MaskMenuItemStyle: ButtonStyle {
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Theme.field : hovering ? Theme.field.opacity(0.6) : .clear,
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .onHover { hovering = $0 }
    }
}

// MARK: - 人 (MASKS-SPEC §6.4, drawing 10)

/// 全部人物 with the count, then a row a person with a 28 square of them; the row under the pointer lights that person in
/// the overlay on the picture (`MaskFinding.hovered`, `MaskStage`). Nobody: one grey row, 未找到人物. A click makes the
/// mask, or joins the picked one with `join`.
struct MaskPeopleRows: View {
    let session: OpenFrameSession
    var join: MaskPart.Join? = nil
    var close: () -> Void = {}
    private var finding: MaskFinding { .shared }

    var body: some View {
        VStack(spacing: 0) {
            if let people = finding.people, people.all != nil || !people.people.isEmpty {
                row(0, title: L("All People"), trailing: "\(people.count)") {
                    Image(systemName: "person.3.fill").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text)
                }
                ForEach(people.people, id: \.number) { p in
                    row(p.number, title: L("Person \(p.number)"), trailing: nil) {
                        if let t = finding.thumbnails[p.number] {
                            Image(uiImage: t).resizable().interpolation(.medium).aspectRatio(contentMode: .fill)
                        } else {
                            Theme.card
                        }
                    }
                }
            } else {
                Text(L("No people found")).font(Theme.Font.ui(13, .medium)).foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading).padding(.leading, 49)
                    .accessibilityIdentifier("layers.people.none")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("layers.people.menu")
    }

    private func row<Glyph: View>(_ n: Int, title: String, trailing: String?, @ViewBuilder glyph: () -> Glyph) -> some View {
        Button {
            close()
            finding.choosePerson(n, session: session, join: join)
        } label: {
            HStack(spacing: 10) {
                glyph().frame(width: 28, height: 28).clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                Text(title).font(Theme.Font.ui(13, .medium)).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 8)
                if let trailing {
                    Text(trailing).font(Theme.Font.ui(12.5, .medium).monospacedDigit()).foregroundStyle(Theme.dim)
                }
            }
            // Under 人's own word.
            .padding(.leading, 43).padding(.trailing, 12)
            .frame(height: 38)
            .contentShape(Rectangle())
        }
        .buttonStyle(MaskMenuItemStyle())
        .padding(.horizontal, 6)
        .onHover { inside in
            if inside { finding.hovered = n } else if finding.hovered == n { finding.hovered = nil }
        }
        .accessibilityLabel(trailing.map { "\(title), \($0)" } ?? title)
        .accessibilityIdentifier("layers.people.\(n)")
    }
}
