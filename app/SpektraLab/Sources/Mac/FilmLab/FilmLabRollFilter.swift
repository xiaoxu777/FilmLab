//  FilmLabRollFilter.swift — 图库's quick filters over the roll in front (design A, the owner chose it 2026-11-23):
//  全部 · 打过星的 · 精选 ★4+ · 还没冲洗 · 已冲洗 · 已导出, each with its count, at the top of the sidebar.
//
//  They narrow what is loaded (`MacLibraryData.images`), on this Mac, and both the 图库 grid and the strip under the
//  picture show the narrowed rows. The store's own filters (the Filters tab) still narrow what is loaded first.
//  还没冲洗 is a picture never opened in 冲洗 (no frame, or a frame never developed); 已导出 is one the export batch
//  saved (`FilmLabExportLog`).
//
//  留用 and 不要 (2026-11-25) are the flags (`FilmLabFlags`); "隐藏不要的" takes the photos not wanted out of every other
//  filter's rows (kept for this Mac in `filmlab.library.hideRejected`), offered once a photo of the roll is flagged so.

import SwiftUI

enum FilmLabRollFilter: String, CaseIterable, Identifiable {
    case all, rated, picks, flagged, rejected, undeveloped, developed, exported
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: L("All Pictures")
        case .rated: L("Rated")
        case .picks: L("Picks ★4+")
        case .flagged: L("Kept")
        case .rejected: L("Rejected")
        case .undeveloped: L("Not Developed Yet")
        case .developed: L("Developed")
        case .exported: L("Exported")
        }
    }

    var symbol: String {
        switch self {
        case .all: "photo.on.rectangle"
        case .rated: "star"
        case .picks: "star.fill"
        case .flagged: "flag"
        case .rejected: "xmark"
        case .undeveloped: "circle.dashed"
        case .developed: "checkmark.circle"
        case .exported: "square.and.arrow.up"
        }
    }

    @MainActor
    func matches(_ row: MacImage, library: FrameCatalog) -> Bool {
        switch self {
        case .all: return true
        case .rated: return row.rating > 0
        case .picks: return row.rating >= 4
        case .flagged: return FilmLabFlags.shared.flag(row) == .pick
        case .rejected: return FilmLabFlags.shared.flag(row) == .reject
        case .undeveloped:
            guard let id = row.develop?.frameID else { return true }
            return !library.hasDeveloped(id)
        case .developed: return !FilmLabRollFilter.undeveloped.matches(row, library: library)
        case .exported:
            guard let id = row.develop?.frameID else { return false }
            return FilmLabExportLog.shared.wasExported(id)
        }
    }
}

/// The filter in front, for this run of the app.
@MainActor
@Observable
final class FilmLabRollFilterState {
    static let shared = FilmLabRollFilterState()
    var current: FilmLabRollFilter = FilmLabCheckArgs.filter ?? .all
    /// The colour label the sidebar's dots narrow to, on top of `current`; nil for any.
    var label: MacColorLabel?
    /// The dots, in the design's order (the five of the strip's menu and keys 6–9).
    static let labels: [MacColorLabel] = [.red, .yellow, .green, .blue, .purple]

    /// The photos flagged 不要 are left out of the rows (of every filter but 不要 itself). Kept for this Mac.
    static let hideRejectedKey = "filmlab.library.hideRejected"
    var hideRejected = UserDefaults.standard.bool(forKey: FilmLabRollFilterState.hideRejectedKey) {
        didSet { if hideRejected != oldValue { UserDefaults.standard.set(hideRejected, forKey: Self.hideRejectedKey) } }
    }

    struct VisibleRows {
        var rows: [MacImage]
        var revision: MacLibraryRowsRevision
    }
    private struct FilterKey: Equatable {
        var store: ObjectIdentifier
        var rows: MacLibraryRowsRevision
        var filter: FilmLabRollFilter
        var label: MacColorLabel?
        var hideRejected: Bool
        var flags: Int, columns: Int, exports: Int
    }
    @ObservationIgnored private var filterKey: FilterKey?
    @ObservationIgnored private var filtered: [MacImage] = []
    @ObservationIgnored private var filteredIDs: [MacImage.ID] = []
    @ObservationIgnored private var filteredRevision = 0

    /// The common All case reads only O(1) revisions and returns the shared action-row buffer.
    func visibleRows(_ store: CatalogSourcesStore, library: FrameCatalog) -> VisibleRows {
        let revision = store.rowsRevision
        guard current != .all || label != nil || hideRejected else {
            return VisibleRows(rows: store.actionRows, revision: revision)
        }
        let flags = hideRejected || current == .flagged || current == .rejected ? FilmLabFlags.shared.revision : 0
        let key = FilterKey(store: ObjectIdentifier(store), rows: revision, filter: current, label: label,
                            hideRejected: hideRejected, flags: flags,
                            columns: (current == .undeveloped || current == .developed) ? store.rowColumnsRevision : 0,
                            exports: current == .exported ? FilmLabExportLog.shared.exported.count : 0)
        if key != filterKey {
            filtered = apply(store.actionRows, library: library)
            let ids = filtered.map(\.id)
            if ids != filteredIDs { filteredIDs = ids; filteredRevision &+= 1 }
            filterKey = key
        }
        var visibleRevision = revision; visibleRevision.filter = filteredRevision + 1
        return VisibleRows(rows: filtered, revision: visibleRevision)
    }

    private struct CountKey: Equatable {
        var store: ObjectIdentifier
        var rows: MacLibraryRowsRevision
        var flags: Int, exports: Int
    }
    @ObservationIgnored private var countKey: CountKey?
    @ObservationIgnored private var rollCounts: [FilmLabRollFilter: Int] = [:]
    func counts(_ store: CatalogSourcesStore) -> [FilmLabRollFilter: Int] {
        let key = CountKey(store: ObjectIdentifier(store), rows: store.rowsRevision,
                           flags: FilmLabFlags.shared.revision, exports: FilmLabExportLog.shared.exported.count)
        if key != countKey {
            var counts: [FilmLabRollFilter: Int] = [:]
            for row in store.actionRows {
                if row.rating > 0 { counts[.rated, default: 0] += 1 }
                if row.rating >= 4 { counts[.picks, default: 0] += 1 }
                switch FilmLabFlags.shared.flag(row) {
                case .pick?: counts[.flagged, default: 0] += 1
                case .reject?: counts[.rejected, default: 0] += 1
                case nil: break
                }
                if let id = row.develop?.frameID, FilmLabExportLog.shared.wasExported(id) { counts[.exported, default: 0] += 1 }
            }
            rollCounts = counts; countKey = key
        }
        // Develop arrivals change these complementary counts, not the rating/flag/export scans.
        var result = rollCounts
        result[.all] = store.total; result[.undeveloped] = store.undevelopedCount
        result[.developed] = max(0, store.actionRows.count - store.undevelopedCount)
        return result
    }

    /// `rows` as the filter in front leaves them.
    func apply(_ rows: [MacImage], library: FrameCatalog) -> [MacImage] {
        let hides = hideRejected && current != .rejected
        guard current != .all || label != nil || hides else { return rows }
        let f = current, label = label
        if f == .exported { _ = FilmLabExportLog.shared.exported } // Only 已导出 depends on exports.
        let flags = FilmLabFlags.shared
        return rows.filter {
            f.matches($0, library: library) && (label == nil || $0.colorLabel == label) && !(hides && flags.flag($0) == .reject)
        }
    }

    /// The filter in front as `MacFilterScroll` reads it, for rows of `revision`: nil when no roll filter narrowed
    /// them (`visibleRows` hands 全部 the store's own revision, whose `filter` is 0; so does the grid that has the
    /// window). A view scrolls when this changes, so the shorter list is not left above the scroll view's offset.
    func scrollScope(_ revision: MacLibraryRowsRevision) -> MacFilterScroll.Scope? {
        revision.filter == 0 ? nil : .init(filter: current.rawValue, label: label?.rawValue, hideRejected: hideRejected)
    }
}

/// The sidebar's 这一卷 block: one row per filter, its count at the trailing edge, the one in front on the card.
struct FilmLabRollFilters: View {
    @Environment(FrameCatalog.self) private var library
    @Environment(AppServices.self) private var model

    var body: some View {
        let state = FilmLabRollFilterState.shared
        let store = model.macLibrary
        let counts = state.counts(store)
        VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: MacMetric.pt(1)) {
            Text(L("This Roll")).font(MacMetric.font(11, .semibold)).foregroundStyle(Theme.dim)
                .padding(.horizontal, MacMetric.pt(8)).padding(.bottom, MacMetric.pt(3))
                .filmLabArrive(2)
            ForEach(Array(FilmLabRollFilter.allCases.enumerated()), id: \.element) { n, f in
                let on = state.current == f
                Button { state.current = f } label: {
                    HStack(spacing: MacMetric.pt(7)) {
                        Image(systemName: f.symbol).font(MacMetric.font(11)).foregroundStyle(on ? Theme.text : Theme.dim)
                            .frame(width: MacMetric.pt(16))
                        Text(f.title).font(MacMetric.font(12.5)).foregroundStyle(on ? Theme.text : Theme.secondaryText)
                        Spacer(minLength: MacMetric.pt(6))
                        Text(f != .all && store.hasMore ? "…" : (counts[f] ?? 0).formatted())
                            .font(MacMetric.font(11)).monospacedDigit().foregroundStyle(Theme.dim)
                    }
                    .padding(.horizontal, MacMetric.pt(8))
                    .frame(height: MacMetric.pt(26))
                    .background { if on { RoundedRectangle(cornerRadius: MacMetric.pt(6), style: .continuous).fill(Theme.card) } }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("filmlab.roll-filter.\(f.rawValue)")
                .filmLabArrive(3 + n)
            }
            hideRejectedRow.filmLabArrive(11)
        }
        .padding(.horizontal, MacMetric.pt(6))
        .padding(.top, MacMetric.pt(6))
        labelDots.filmLabArrive(12)
        }
        // Facet filters need the whole collection; paging is asynchronous and the grid stays lazy.
        .task(id: "\(store.selectedSourceID?.uuidString ?? "")|\(store.selectedCollectionID ?? "")|\(store.query)|\(store.total)|\(store.hasMore)") { await store.loadAll() }
    }

    /// "隐藏不要的": a tick under the filters, there once the roll has a photo flagged 不要 (or while it is on).
    @ViewBuilder private var hideRejectedRow: some View {
        let state = FilmLabRollFilterState.shared
        if state.hideRejected || (state.counts(model.macLibrary)[.rejected] ?? 0) > 0 {
            Button { state.hideRejected.toggle() } label: {
                HStack(spacing: MacMetric.pt(7)) {
                    FilmLabCheckMark(on: state.hideRejected, size: 12).frame(width: MacMetric.pt(16))
                    Text(L("Hide Rejected")).font(MacMetric.font(12)).foregroundStyle(Theme.secondaryText)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, MacMetric.pt(8))
                .frame(height: MacMetric.pt(26))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(state.hideRejected ? .isSelected : [])
            .accessibilityIdentifier("filmlab.roll-filter.hide-rejected")
        }
    }

    /// 色标: a dot per colour; one clicked narrows the grid and the strip to it, clicked again lets go.
    private var labelDots: some View {
        let state = FilmLabRollFilterState.shared
        return VStack(alignment: .leading, spacing: MacMetric.pt(6)) {
            Text(L("Colour Label")).font(MacMetric.font(11, .semibold)).foregroundStyle(Theme.dim)
            HStack(spacing: MacMetric.pt(10)) {
                ForEach(FilmLabRollFilterState.labels, id: \.self) { label in
                    let on = state.label == label
                    Button { state.label = on ? nil : label } label: {
                        Circle().fill(MacWords.color(label.rawValue) ?? Theme.dim)
                            .frame(width: MacMetric.pt(12), height: MacMetric.pt(12))
                            .padding(MacMetric.pt(3))
                            .overlay { if on { Circle().strokeBorder(Theme.text, lineWidth: 1.5) } }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(MacWords.colorName(label.rawValue))
                    .accessibilityLabel(MacWords.colorName(label.rawValue))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, MacMetric.pt(14))
        .padding(.top, MacMetric.pt(8)).padding(.bottom, MacMetric.pt(10))
    }
}
