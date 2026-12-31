//  MacFilterScroll.swift — where the browser lands when the roll's quick filter changes (the owner, 2026-12-21:
//  "选择“选择”旗帜的时候，左侧照片栏不会自动上翻，看起来就跟没有照片一样").
//
//  The roll's filters (`FilmLabRollFilterState`: 全部 · 打过星的 · 精选 · 留用 · 不要 · …, the colour dots, 隐藏不要的)
//  narrow the rows on this Mac, after the store, so none of the grid's own resets (a project, a collection, the
//  store's query) saw them change: the scroll view kept the longer list's offset, a shorter list ended above it, and
//  the grid looked empty. Asking `ScrollViewProxy.scrollTo` for the top did not help, at once or a frame later, and
//  neither did setting the UIScrollView's offset: SwiftUI put its old offset back (seen on screen, 2026-12-21). So
//  the grid and the strip take the filter's `Scope` as their scroll view's identity: a new filter is a new scroll
//  view, which starts at the top, and on appearing it goes to `landing` — the photo in focus when the new rows still
//  hold it, else the first chosen photo they hold, else it stays at the top.
//
//  Foundation only, so `tools/filter_scroll_selftest.swift` holds the decision; the views only carry it out
//  (`MacLibraryGrid.grid`, `FilmStripBar`).

import Foundation

enum MacFilterScroll {
    /// The roll filter rows went through: the filter's raw value, the colour dot's, and 隐藏不要的. Nil for rows no
    /// roll filter narrowed (全部 with nothing hidden, or the grid that has the window, which shows every row). Only
    /// these three, not the rows' revision: a photo flagged off under 留用 leaves the list, and the rest stay where
    /// the person put them.
    struct Scope: Hashable {
        var filter: String
        var label: Int?
        var hideRejected: Bool
    }

    /// The photo to scroll to in `rows` when the scroll view appears: `focus` if they hold it, else the first of
    /// `selection` in the rows' order, else nil (the top).
    static func landing<C: Collection>(rows: C, focus: C.Element?, selection: Set<C.Element>) -> C.Element?
    where C.Element: Hashable {
        if let focus, rows.contains(focus) { return focus }
        return selection.isEmpty ? nil : rows.first(where: { selection.contains($0) })
    }
}
