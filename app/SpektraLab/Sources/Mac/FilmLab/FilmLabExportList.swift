//  FilmLabExportList.swift — 导出 › 用在哪儿's list: one ground, a row a choice, one mark that moves to the row chosen.
//
//  Both editions' (2026-12-26, the owner on the installed trial: 「我觉得这个太窄了，而且点击的时候就是很生硬的点到了。同时你
//  pro 的界面也没改」): 普通版's places (`FilmLabExportPurposeCards`) and 专业版's saved recipes (`RecipeChips(list:)`) are
//  rows of it, so the two cannot drift apart again.
//
//  Why a press was a snap: the list stands inside its section's fold, and `FilmLabFold` clears every animation its
//  content inherits (a fold must not animate what it uncovers). A `withAnimation` round the choice therefore reached
//  nothing here. Everything in this file moves by a value of its own (`.animation(_:value:)`), which the fold lets be:
//
//  - **the mark** (a plate and its tick) is the list's, one for all of it, never one a row: it slides, and grows over
//    what unfolds under the row, on the column's own disclosure motion (`FilmLabSectionMotion`);
//  - **what unfolds** is a `FilmLabFold` under each row, on that same motion, its height told and not measured, so
//    the plate and the fold end on the same line in every frame;
//  - **the row** answers the pointer (`onHover`) and the press before anything is chosen; its ink crosses over.
//  Under Reduce Motion nothing travels: the mark fades out of one row and into the other, and the press only dims.

import SwiftUI

/// The list's ground and its mark. `rows` are `FilmLabExportListRow`s, each with its fold after it: every row is
/// `pitch` tall and only the chosen one has anything unfolded, so the chosen row rests at `chosen × pitch`.
struct FilmLabExportList<Rows: View>: View {
    let pitch: CGFloat
    /// The chosen row's place; nil while the settings are no row's.
    let chosen: Int?
    /// What is unfolded under it, in points.
    var unfolded: CGFloat = 0
    @ViewBuilder let rows: () -> Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: rows)
            .background(alignment: .topLeading) { mark(.plate) }
            // Over the rows: on the plate it went behind the button of a row still folding, for a frame or two.
            .overlay(alignment: .topLeading) { mark(.tick) }
            .background(Theme.card.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 12)
    }

    private func mark(_ part: FilmLabExportListMark.Part) -> some View {
        FilmLabExportListMark(part: part, pitch: pitch, chosen: chosen, unfolded: unfolded)
    }
}

/// The mark's plate, under the rows, or its tick, over them: one place and one motion, so they travel as one.
private struct FilmLabExportListMark: View {
    enum Part { case plate, tick }
    let part: Part
    let pitch: CGFloat
    let chosen: Int?
    let unfolded: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        let calm = FilmLabSpring.reduced(reduce)
        ZStack(alignment: .topLeading) {
            if let chosen {
                Group {
                    switch part {
                    case .plate:
                        RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field.opacity(0.72))
                            .frame(height: pitch + unfolded - 2 * Self.inset)
                            .padding(.horizontal, Self.inset)
                    case .tick:
                        // Selection is white, never the accent (PAGES.md §4.1). Every row leaves its room
                        // (`FilmLabExportListRow.tickRoom`).
                        Image(systemName: "checkmark").font(Theme.Font.ui(11.5, .bold)).foregroundStyle(Theme.text)
                            .frame(width: FilmLabExportListRow<EmptyView>.tickRoom, height: pitch - 2 * Self.inset)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .padding(.trailing, FilmLabExportListRow<EmptyView>.margin)
                    }
                }
                    .offset(y: CGFloat(chosen) * pitch + Self.inset)
                    // Reduce Motion: another row's mark is another view, so the two cross in place.
                    .id(calm ? chosen : -1)
                    .transition(.opacity)
            }
        }
        .animation(FilmLabSectionMotion.animation(reduce), value: chosen)
        .transaction { $0.disablesAnimations = false }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The plate's air to the list's edge and to the next row.
    static let inset: CGFloat = 4
}

/// One choice: its glyph, its name (a word after it, a line under it), what it makes at the row's end. The whole row is
/// the button.
struct FilmLabExportListRow<Glyph: View>: View {
    let title: String
    /// A word after the name: 原图, 最高质量.
    var tag: String? = nil
    /// A line under the name: what the choice is for.
    var note: String? = nil
    /// At the row's end, where the eye runs down the choices: about how large the file is, or how it is made. As many of
    /// them as fit beside the name, from the first; never one cut short ("Full  Quality…" in English, at the
    /// column's own width).
    var details: [String] = []
    let on: Bool
    /// The hairline over the row; none at the list's top, nor on either side of the mark.
    var rule = true
    let pitch: CGFloat
    let action: () -> Void
    @ViewBuilder let glyph: () -> Glyph
    @State private var hovering = false

    static var margin: CGFloat { 14 }
    static var tickRoom: CGFloat { 14 }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                glyph().frame(width: 22, height: 22).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    if let tag {
                        // After the name, or under it where a longer language leaves no room for both.
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) { name; quiet(tag, 12) }.fixedSize()
                            VStack(alignment: .leading, spacing: 2) { name; quiet(tag, 11.5) }
                        }
                    } else {
                        name
                    }
                    if let note { quiet(note, 11.5) }
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
                if !details.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        ForEach(Array(stride(from: details.count, to: 0, by: -1)), id: \.self) { n in
                            Text(details.prefix(n).joined(separator: "   ")).font(Theme.Font.ui(12)).monospacedDigit()
                                .foregroundStyle(Theme.dim).lineLimit(1).fixedSize()
                        }
                    }
                    // Its words before the spacer's air, after the name's.
                    .layoutPriority(0.5)
                }
                Color.clear.frame(width: Self.tickRoom, height: 1)
            }
            .foregroundStyle(on || hovering ? Theme.text : Theme.secondaryText)
            .padding(.horizontal, Self.margin)
            .frame(height: pitch)
            .contentShape(Rectangle())
        }
        .buttonStyle(FilmLabExportPressStyle(hovering: hovering && !on, radius: 9, inset: 4))
        .onHover { hovering = $0 }
        .overlay(alignment: .top) { FilmLabExportListRule(shown: rule) }
        .animation(.easeOut(duration: 0.18), value: on)
        .animation(.easeOut(duration: 0.12), value: hovering)
        .transaction { $0.disablesAnimations = false }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }

    /// One weight chosen or not: a name that grew bolder under the press was half of the snap.
    private var name: some View { Text(title).font(Theme.Font.ui(14, .medium)).lineLimit(1) }
    private func quiet(_ words: String, _ size: CGFloat) -> some View {
        Text(words).font(Theme.Font.ui(size)).foregroundStyle(Theme.dim).lineLimit(1)
    }
}

/// The hairline over a row, from where its words begin to the list's edge.
struct FilmLabExportListRule: View {
    let shown: Bool
    var body: some View {
        Rectangle().fill(Theme.rule).frame(height: 1).padding(.leading, FilmLabExportListRow<EmptyView>.margin + 34)
            .opacity(shown ? 1 : 0)
            .animation(.easeOut(duration: 0.18), value: shown)
            .allowsHitTesting(false)
    }
}

/// A press that is felt before it is let go: the ground lights under the pointer, more while it is held, and the words
/// settle a hair. Not `PressStyle`: that dims the whole label, which on a row as wide as the column reads as a blink.
struct FilmLabExportPressStyle: ButtonStyle {
    let hovering: Bool
    let radius: CGFloat
    var inset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduce

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .scaleEffect(pressed && !FilmLabSpring.reduced(reduce) ? 0.985 : 1)
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Theme.text.opacity(pressed ? 0.10 : hovering ? 0.05 : 0))
                    .padding(inset)
            }
            .animation(FilmLabSpring.press(reduce: reduce), value: pressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .transaction { $0.disablesAnimations = false }
    }
}
