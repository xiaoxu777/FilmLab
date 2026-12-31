//  LayersEntry.swift — the way into the 蒙版 page and the way back, in one place under the histogram (方案 A, the owner's
//  pick 2026-12-26, drawings A-1 and A-2; `LayersStage`).
//
//  The mode's own column has one row, 「蒙版 ›」 (a pair's 半格组, a double's 多重曝光); the page has 「‹ 返回冲洗」 or
//  「‹ 返回二级调色」 in its place. Each is the whole width to press, and one fades into the other as the column under them
//  steps, so the way back is where the way in was.

import SwiftUI

struct LayersHead: View {
    let session: OpenFrameSession
    let open: Bool
    /// The column the page goes back to: 冲洗 or 二级调色.
    let mode: WorkspaceMode
    @Environment(\.accessibilityReduceMotion) private var reduce

    static let height: CGFloat = 44

    var body: some View {
        ZStack {
            if open {
                LayersBackBar(session: session, mode: mode).transition(.opacity)
            } else {
                LayersEntryRow(session: session).transition(.opacity)
            }
        }
        .frame(height: Self.height)
        .animation(FilmLabModeMotion.still ? nil : .easeInOut(duration: 0.2 * FilmLabModeMotion.slow), value: open)
        // The column clears inherited animations; this fade is its own.
        .transaction { $0.disablesAnimations = false }
        #if DEBUG && targetEnvironment(macCatalyst)
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { LayersHeadProbe.frame = $0 }
        #endif
    }
}

/// 「蒙版 只调照片的一部分 ›」, and once there are some 「蒙版 3 个 ›」; a pair's and a double's pictures the same way.
private struct LayersEntryRow: View {
    let session: OpenFrameSession
    @Environment(FrameCatalog.self) private var library
    @State private var hovering = false

    var body: some View {
        let piece = session.layerPiece
        let rows = LayerRules.listed(LayerRules.rows(piece, layers: session.chromeMaskLayers, has: { library.frame($0) != nil }))
        let lacking = piece.isSingle ? 0 : rows.filter { $0.photograph == nil }.count
        Button { LayersStage.shared.enter(session) } label: {
            HStack(spacing: 6) {
                // The column's headers have their fold's chevron here.
                Color.clear.frame(width: 12, height: 1)
                Image(systemName: symbol(piece)).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text)
                    .frame(width: 22, height: 22)
                    .background(Theme.field.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
                Text(title(piece)).font(Theme.Font.ui(13.5, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                if rows.isEmpty {
                    Text(L("Adjust part of the photo")).font(Theme.Font.ui(12, .medium)).foregroundStyle(Theme.dim).lineLimit(1)
                }
                Spacer(minLength: 0)
                if lacking > 0 {
                    Text(L("\(lacking) missing")).font(Theme.Font.ui(12.5, .medium)).foregroundStyle(Theme.accent).lineLimit(1)
                } else if !rows.isEmpty {
                    Text(piece.isSingle ? L("\(rows.count)", as: "how many masks") : L("\(rows.count) pictures"))
                        .font(Theme.Font.ui(12.5, .medium)).foregroundStyle(Theme.secondaryText).lineLimit(1)
                }
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.secondaryText)
            }
            .padding(.leading, 10).padding(.trailing, 14)
            .frame(maxWidth: .infinity).frame(height: 38)
            .background(hovering ? Theme.field.opacity(0.4) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .filmLabAdjustmentCard()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title(piece))
        .accessibilityValue(piece.isSingle ? L("\(rows.count)", as: "how many masks") : L("\(rows.count) pictures"))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("layers.enter")
    }

    private func title(_ piece: LayerPiece) -> String {
        switch piece {
        case .single: L("Masks")
        case .pair: L("Half-Frame Pair")
        case .double: L("Double Exposure")
        }
    }

    private func symbol(_ piece: LayerPiece) -> String {
        switch piece {
        case .single: "circle.lefthalf.filled"
        case .pair: "rectangle.split.2x1"
        case .double: "square.on.square"
        }
    }
}

/// 「‹ 返回冲洗」 with Esc said at its end, a line under it. While a tool is in the hand Esc puts that down first, so the
/// cap stands beside the tool instead (`MaskToolBlock`).
private struct LayersBackBar: View {
    let session: OpenFrameSession
    let mode: WorkspaceMode
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 0) {
            Button { LayersStage.shared.leave(session) } label: {
                HStack(spacing: 8) {
                    HStack(spacing: 7) {
                        Image(systemName: "chevron.left").font(.system(size: 12, weight: .bold))
                        Text(L("Back to \(mode.title)")).font(Theme.Font.ui(13.5, .semibold)).lineLimit(1)
                    }
                    .foregroundStyle(Theme.text)
                    .padding(.leading, 11).padding(.trailing, 14).frame(height: 30)
                    .background(hovering ? Theme.dim.opacity(0.45) : Theme.field, in: Capsule())
                    Spacer(minLength: 8)
                    if MaskTools.shared.lit == nil { LayerKeyCap("Esc") }
                }
                .padding(.leading, 10).padding(.trailing, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityLabel(L("Back to \(mode.title)"))
            .accessibilityIdentifier("layers.back")
            FoldRule()
        }
    }
}

/// A key said beside what it does.
struct LayerKeyCap: View {
    let key: String
    init(_ key: String) { self.key = key }
    var body: some View {
        Text(verbatim: key).font(Theme.Font.ui(11, .medium)).foregroundStyle(Theme.dim).lineLimit(1).fixedSize()
            .padding(.horizontal, 6).frame(height: 18)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.field, lineWidth: 1))
            .accessibilityHidden(true)
    }
}
