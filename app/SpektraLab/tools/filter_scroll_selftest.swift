import Foundation

// `MacFilterScroll` (Sources/Mac/LibraryUI/MacFilterScroll.swift): where the browser lands when the roll's quick
// filter changes (the owner, 2026-12-21: "选择“选择”旗帜的时候，左侧照片栏不会自动上翻，看起来就跟没有照片一样").
// The grid and the strip are rebuilt, at the top, when the filter's `Scope` changes; `landing` is where they go then.
@main enum FilterScrollSelftest {
    static func main() {
        typealias Scope = MacFilterScroll.Scope
        let kept = Scope(filter: "flagged", label: nil, hideRejected: false)
        let picks = Scope(filter: "picks", label: nil, hideRejected: false)
        let keptRed = Scope(filter: "flagged", label: 1, hideRejected: false)
        let hidden = Scope(filter: "all", label: nil, hideRejected: true)
        let rows = Array(1...400)
        let narrowed = [3, 120, 250, 399]
        var count = 0
        func hold(_ ok: Bool, _ what: String) {
            guard ok else { print("FAIL: \(what)"); exit(1) }
            count += 1
        }
        func landing(_ rows: [Int], focus: Int?, selection: Set<Int> = []) -> Int? {
            MacFilterScroll.landing(rows: rows, focus: focus, selection: selection)
        }

        // The report: 全部 → 留用 with the list scrolled far down and the photo in focus not kept.
        hold(landing(narrowed, focus: 380) == nil, "全部 → 留用, the focus left out: the grid stays at the top, not past the shorter list")
        hold(landing(narrowed, focus: nil) == nil, "全部 → 留用 with nothing in focus: the top")
        hold(landing([], focus: 12, selection: [12]) == nil, "a filter that leaves nothing: the top (the empty note shows)")
        // The photo in focus is still there: it stays in view.
        hold(landing(narrowed, focus: 250) == 250, "全部 → 留用, the focus kept: scrolled to it")
        hold(landing(rows, focus: 250, selection: [7]) == 250, "留用 → 全部: back to the photo in focus, before any chosen one")
        // No focus of its own, but chosen photos among the rows: the first of them, in the rows' order.
        hold(landing(narrowed, focus: 7, selection: [399, 120, 8]) == 120, "the focus left out: the first chosen photo still shown")
        hold(landing(narrowed, focus: nil, selection: [5, 6]) == nil, "none of the chosen photos shown: the top")
        // Every quick filter is its own scroll view: another filter, a colour dot, 隐藏不要的.
        hold(Set<Scope?>([nil, kept, picks, keptRed, hidden]).count == 5, "全部, 留用, 精选, a colour dot on 留用, 隐藏不要的: each a new scroll view")
        // Not a change of filter: the grid stays where the person put it.
        hold(Scope(filter: "flagged", label: nil, hideRejected: false) == kept, "the same filter (a photo un-flagged under 留用 leaves the list): the same scroll view")
        print("filter scroll: \(count) passed, 0 skipped")
    }
}
