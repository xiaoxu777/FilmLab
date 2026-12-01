import Foundation

@MainActor
enum FilmLabSourceStatusCheck {
    // A one-row programmatic selection can differ from the open picture. During this check's
    // landing only, restoring it must not trigger the strip's normal click-to-open action.
    private(set) static var restoringSingle: MacImage.ID?

    static func launch() {
        let name = FilmLabCheckArgs.value("--filmlab-source-open")
        let select = FilmLabCheckArgs.value("--filmlab-source-select")
        guard name != nil || select != nil, let store = FilmLabSourceStatus.shared.store, let model = store.model else { return }
        Task {
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            let names = Set((select ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
            var paging: Task<Void, Never>?, pagingSource: UUID?
            defer { paging?.cancel() }
            while ContinuousClock.now < deadline {
                if store.sourceStatus.ready, let source = store.selectedSourceID, !store.images.isEmpty,
                   store.images.allSatisfy({ $0.id.source == source }) {
                    let rows = store.images
                    let open = name.flatMap { file in rows.first { $0.fileName == file } }
                    if store.hasMore, select != nil || open == nil {
                        if pagingSource != source {
                            paging?.cancel()
                            pagingSource = source
                            paging = Task {
                                await store.loadAll()
                                if pagingSource == source { pagingSource = nil }
                            }
                        }
                    } else if name == nil || open != nil {
                        let selected = select == "all" ? rows : rows.filter { names.contains($0.fileName) }
                        if select == nil || select == "all" || Set(selected.map(\.fileName)) == names {
                            await apply(open, selection: select == nil ? nil : Set(selected.map(\.id)),
                                        store: store, model: model, deadline: deadline)
                            return
                        }
                    }
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            Log.warn(.library, "source check timed out waiting for selected source rows",
                     ["open": name ?? "", "select": select ?? ""])
        }
    }

    private static func apply(_ row: MacImage?, selection: Set<MacImage.ID>?, store: CatalogSourcesStore,
                              model: AppServices, deadline: ContinuousClock.Instant) async {
        let browser = MacLibraryBrowser.shared
        if let selection { browser.selection = selection }
        let focus = row?.id ?? store.images.first(where: { browser.selection.contains($0.id) })?.id
        browser.focus = focus
        browser.anchor = focus
        browser.scrollTarget = focus
        guard let row else { return }
        let home = FilmLabHome.shared
        home.welcome = false
        if home.shown { home.hideHome() }
        if selection == nil { browser.selection = [row.id] }
        if let selection, selection.count == 1, !selection.contains(row.id) { restoringSingle = selection.first }
        defer { restoringSingle = nil }

        let pulse = store.sourceStatus.pulse
        MacLibraryGo.open(row, carrySelection: browser.selection.count <= CatalogSourcesStore.carryLimit, model: model)
        guard store.sourceStatus.pulse == pulse else { return } // Offline and never adopted: the banner owns the nudge.
        FilmLabCheckArgs.applyMode()
        guard let selection else { return }

        // The shell follows the newly published toolbar frame and selects its row. Put back
        // the explicitly requested selection once that normal double-click navigation lands.
        var stable = 0
        while ContinuousClock.now < deadline, store.selectedSourceID == row.id.source {
            try? await Task.sleep(for: .milliseconds(50))
            if case .develop(let id) = MacShellPath.develop(model.router.path), MacShellBar.shared.develop?.frameID == id,
               store.frameID(path: row.url.path, variant: row.variant, primary: row.isPrimaryVariant) == id {
                if browser.selection != selection { browser.selection = selection; stable = 0 }
                else { stable += 1 }
                if stable == 2 { return }
            }
        }
    }
}
