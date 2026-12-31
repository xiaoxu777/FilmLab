//  MacImportSession.swift — the import page's state and the import itself (2026-10-24).
//
//  The owner: "keep them on the external disk, let our own .spkcatalog be created, and import in batches
//  … choose either to keep them in their original place or copy them to a selectable folder location —
//  the same behaviour as Capture One's." One session is one pass of the flow: what was picked in Finder,
//  what the scan found (`MacImportScan`), the choices of Capture One's Import Images window (Import From,
//  Import To, Filters), the selection (its own `MacLibraryBrowser`, never `.shared`), and the run.
//
//  Completed copies are registered in chunks. Helper references and Capture copies commit one file at a time:
//  - **Add to Catalog** (Capture One's "Current Location"): the files are referenced where they are.
//  - **Copy to Folder**: the app copies each file under the chosen folder itself, keeping the path below
//    the picked folder ("_prints/x.tif"), never overwriting ("_1", "_2" as the helper does), then adds the
//    copies by reference. The originals are only read.
//  - **Copy into the Catalog** (or the session's Capture folder): the helper copies (`mode: copy`).
//  The first chunk that adds anything makes the import's one Recent Imports album; the others go into it
//  (`MacLibraryData.importChunk`). Then the library shows the destination and that album.
//
//  Not a watched folder: `folders.add` is a sync, this is an import (the lead, 2026-10-24).

import Foundation
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class MacImportSession {
    /// The rows' source id in the page's grid: not a source of the store's.
    nonisolated static let gridSource = UUID(uuidString: "5B4C1A00-0000-4000-8000-0000000000F1")!
    /// Completed folder copies per catalog transaction.
    static let chunkSize = 200

    enum Placement: String, CaseIterable, Hashable {
        /// Referenced where they are (Capture One's "Add to Catalog — your files stay where they are").
        case inPlace
        /// Copied by the app under a chosen folder, then referenced there.
        case copyToFolder
        /// Copied by the helper into the catalog's `Originals/yyyy/mm/dd`, or a session's `Capture`.
        case intoLibrary
    }

    enum Destination: Hashable {
        case source(MacSource.ID)
        /// A `.spkcatalog` made when the import starts (`newCatalogName` in `newCatalogFolder`).
        case newCatalog
    }

    struct Result: Equatable {
        var destination: MacSource.ID
        var added = 0
        var existing = 0
        var copied = 0
        var failed: [String: String] = [:]
        var album: String?
        var chunks = 0
        var seconds: Double = 0
        /// Where each picked file landed (itself, or its copy), in the order imported.
        var files: [URL] = []
    }

    let store: any MacLibraryData
    /// Captured on opening the page; explicit values let import checks own their preferences and destination.
    private let importMode: FilmLabImport.Mode
    let photoFolder: URL
    /// The page's selection, marquee and keys: its own, so the library's selection is left as it was. Its width
    /// beside the viewer is the import page's own, kept across launches (2.4.1 E3: culling wants a wider browser
    /// than the library's); until the divider is first dragged here it is the library's.
    let browser = MacLibraryBrowser(widthKey: MacImportSession.browserWidthKey)
    static let browserWidthKey = "mac.import.browserWidth"

    // Import From
    private(set) var picked: [URL] = []
    /// Some picks are copies the system handed over for a drop from another app (`MacImportDrop`), in a
    /// temporary folder: they are copied into the catalog or to a folder, never referenced there.
    private(set) var picksAreCopies = false
    var includeSubfolders = true { didSet { if includeSubfolders != oldValue { rescan() } } }
    var excludeDuplicates = true { didSet { refreshRows() } }

    // What was found
    private(set) var files: [MacFoundFile] = []
    private(set) var tally = MacImportScan.Tally()
    private(set) var scanning = false
    private(set) var readingHeaders = false
    /// The visible rows (filters applied), in name order, as the grid's `MacImage`s.
    private(set) var rows: [MacImage] = []
    private var byPath: [String: Int] = [:]

    // Filters (Capture One's: format, date). Empty is "all".
    var formats: Set<String> = [] { didSet { if formats != oldValue { refreshRows() } } }
    var days: Set<String> = [] { didSet { if days != oldValue { refreshRows() } } }

    // Import To
    var destination: Destination? { didSet { if destination != oldValue { destinationChanged() } } }
    var placement: Placement = .inPlace
    var copyFolder: URL?
    private(set) var otherCopyFolder: URL?
    var newCatalogName = "FilmLab Catalog"
    var newCatalogFolder = URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Pictures")
    private(set) var existing: MacImportExisting?
    private(set) var loadingExisting = false

    // The run
    private(set) var progress: FilmLabImportProgress?
    private(set) var result: Result?
    private(set) var problem: String?
    private var receiving = 0
    /// The page's Finder panel is up (`MacImportPage.ask`): a drop then is refused, never wiped by the
    /// panel's answer (`MacImportDrop.accepts`).
    var finderUp = false
    /// `close()` has run (Cancel, an import done): the page is going and takes no more drops.
    @ObservationIgnored private(set) var closed = false
    #if DEBUG
    /// The page's Cancel, for the driver and the checks (`MacImportFlow.finish`; it holds no view).
    @ObservationIgnored var debugCancel: (() -> Void)?
    #endif

    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var existingTask: Task<Void, Never>?
    @ObservationIgnored private var choices: [FilmLabPickedURL] = []
    private(set) var pickedTitle = ""
    @ObservationIgnored private var scoped: [URL] = []
    @ObservationIgnored private var copiedPicks: Set<URL> = []
    @ObservationIgnored private var copyFolderScope: URL?
    @ObservationIgnored private var scanStarted = ContinuousClock.now
    /// How long the last scan's listing and headers took, seconds.
    private(set) var listedIn: Double?
    private(set) var scannedIn: Double?

    init(store: any MacLibraryData, importMode: FilmLabImport.Mode? = nil, photoFolder: URL? = nil) {
        self.store = store
        self.importMode = importMode ?? FilmLabImport.shared.mode
        self.photoFolder = photoFolder ?? FilmLabImport.shared.folder
        destination = Self.defaultDestination(store)
        copyFolder = self.photoFolder
        placement = defaultPlacement
        destinationChanged()
    }

    /// A word for the page's status line from outside it (a drop that held nothing to import).
    func say(_ words: String) { problem = words }

    /// Ends the session: the scan stopped, security-scoped access given back, a drop's temporary copies
    /// removed (an import has copied them by then: `picksAreCopies` never lets them be referenced).
    func close() {
        guard !closed else { return }
        closed = true
        scan?.cancel()
        existingTask?.cancel()
        if let progress { progress.cancel() } else { releaseInputs() }
    }

    private func releaseInputs() {
        FilmLabPickedURL.release(scoped)
        scoped = []
        copyFolderScope?.stopAccessingSecurityScopedResource()
        copyFolderScope = nil
        let temporary = Array(copiedPicks)
        Task.detached { MacImportDrop.discard(temporary) }
    }

    // MARK: - Import From

    /// Import's picker also opens library documents. A catalog is a source, never a folder to crawl
    /// for previews and Originals. In a mixed pick, photo files go into the last writable source opened.
    /// True means only libraries were picked and the import page can close.
    /// `adding`: Add… or a drop on the open page — the pictures join what was picked. `copies`: they are a drop's
    /// temporary copies (`picksAreCopies`).
    func receivePicks(_ urls: [URL], adding: Bool = false, copies: Bool = false) async -> Bool {
        guard !closed else { return false }
        problem = nil
        receiving += 1
        defer { receiving -= 1 }
        let (batch, grants) = await Task.detached(priority: .userInitiated) {
            let grants = urls.filter { $0.startAccessingSecurityScopedResource() }
            return (FilmLabPickedURL.read(urls, documents: true), grants)
        }.value
        var retained = false
        defer { if !retained { FilmLabPickedURL.release(grants) } }
        guard !closed, progress == nil else {
            if copies { Task.detached { MacImportDrop.discard(urls) } }
            return false
        }
        let documents = batch.filter(\.document)
        let photos = batch.filter { !$0.document }
        FilmLabImportProbe.shared?.mark("classified", count: photos.count)
        for document in documents {
            let url = document.url
            do {
                let source = try await store.open(url)
                if source.kind == .catalog || source.kind == .session { destination = .source(source.id) }
            } catch {
                problem = error.localizedDescription
                return false
            }
        }
        guard !closed else { return false }
        if photos.isEmpty { return !documents.isEmpty && !adding }
        let first = picked.isEmpty
        if !adding {
            let kept = Set(photos.map(\.url))
            let discarded = Array(copiedPicks.subtracting(kept))
            Task.detached { MacImportDrop.discard(discarded) }
            FilmLabPickedURL.release(scoped)
            scoped = []
            choices = []
            copiedPicks.formIntersection(kept)
        }
        retained = true
        scoped += grants
        var known = Set(choices.map(\.key))
        choices += photos.filter { known.insert($0.key).inserted }
        if copies { copiedPicks.formUnion(photos.map(\.url)) }
        updatePicks()
        if picksAreCopies, placement == .inPlace { usePhotoFolder() }
        if first, existing == nil, !loadingExisting { readExisting() }
        rescan()
        FilmLabImportProbe.shared?.mark("scan_started", count: picked.count)
        return false
    }

    private func updatePicks() {
        picked = choices.map(\.url)
        pickedTitle = makePickedTitle(folders: choices.reduce(0) { $0 + ($1.directory ? 1 : 0) })
        picksAreCopies = !copiedPicks.isEmpty
    }

    func removePick(_ url: URL) {
        guard progress == nil, !closed else { return }
        choices.removeAll { $0.url == url }
        if copiedPicks.remove(url) != nil { Task.detached { MacImportDrop.discard([url]) } }
        let released = scoped.filter { $0 == url }
        scoped.removeAll { $0 == url }
        FilmLabPickedURL.release(released)
        updatePicks()
        rescan()
    }

    /// These are page choices only; neither writes the import preferences in Settings.
    func usePhotoFolder() {
        copyFolder = photoFolder
        placement = .copyToFolder
    }

    func useOtherFolder(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        copyFolderScope?.stopAccessingSecurityScopedResource()
        copyFolderScope = access ? url : nil
        otherCopyFolder = url
        copyFolder = url
        placement = .copyToFolder
    }

    /// "115NZ7_2", "3 folders, 2 files".
    private func makePickedTitle(folders: Int) -> String {
        if picked.count == 1, let one = picked.first { return one.lastPathComponent }
        let probe = FilmLabImportProbe.shared
        let started = probe.map { _ in ProcessInfo.processInfo.systemUptime }
        defer { if let started { probe?.measuredTitle(since: started) } }
        let loose = picked.count - folders
        switch (folders, loose) {
        case (_, 0): return L("\(folders) folders")
        case (0, _): return L("\(loose) files")
        default: return L("\(folders) folders, \(loose) files")
        }
    }

    func rescan() {
        scan?.cancel()
        scanning = false
        readingHeaders = false
        files = []
        byPath = [:]
        rowCache = [:]
        duplicates = []
        formatCounts = []
        dayCounts = []
        tally = .init()
        browser.collectionChanged()
        listedIn = nil
        scannedIn = nil
        formats = []
        days = []
        refreshRows()
        guard !picked.isEmpty else { return }
        scanning = true
        readingHeaders = true
        scanStarted = .now
        let stream = MacImportScan.run(picked, subfolders: includeSubfolders)
        scan = Task { [weak self] in
            for await event in stream {
                guard let self, !Task.isCancelled else { return }
                self.take(event)
            }
        }
    }

    /// Waits for the scan in hand to finish (the check's; the page just watches `scanning`).
    func scanFinished() async {
        await scan?.value
    }

    private func take(_ event: MacImportScan.Event) {
        switch event {
        case .found(let batch, let rows):
            files = batch
            rowCache = rows
            indexDuplicates()
            updateCounts()
            reindex()
            refreshRows()
        case .headers(let read, let rows):
            var updated = files
            var dropped = false
            for (path, header) in read {
                guard let i = byPath[path] else { continue }
                if let header {
                    updated[i].header = header
                    updated[i].headerRead = true
                    rowCache[path] = rows[path]
                } else {
                    updated[i].headerRead = true
                    updated[i].header = nil
                    rowCache.removeValue(forKey: path)
                    dropped = true
                }
            }
            if dropped { updated.removeAll { $0.headerRead && $0.header == nil } }
            files = updated
            if dropped { reindex(); indexDuplicates() }
            updateCounts()
            refreshRows()
        case .listed(let t):
            tally = t
            scanning = false
            listedIn = seconds(since: scanStarted)
            FilmLabImportProbe.shared?.mark("listed", count: t.pictures)
        case .done(let t):
            tally = t
            scanning = false
            readingHeaders = false
            // A rescan (Include Subfolders, picks added) keeps the checks of the pictures it found again.
            if !checked.isEmpty { checked.formIntersection(Set(files.map { Self.rowID($0.url) })) }
            scannedIn = seconds(since: scanStarted)
            FilmLabImportProbe.shared?.mark("scan_done", count: t.pictures)
            FilmLabImportProbe.shared?.reportUI()
        }
    }

    private func reindex() {
        byPath = Dictionary(files.enumerated().map { ($1.url.path, $0) }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: - rows, filters, duplicates

    /// The formats found, with counts: "NEF 628", "JPG 1".
    private(set) var formatCounts: [(format: String, count: Int)] = []
    private(set) var dayCounts: [(day: String, count: Int)] = []
    @ObservationIgnored private var rowCache: [String: MacImage] = [:]
    private func updateCounts() {
        var formats: [String: Int] = [:], days: [String: Int] = [:]
        for file in files {
            formats[file.format, default: 0] += 1
            days[Self.day(file), default: 0] += 1
        }
        formatCounts = formats.map { ($0.key, $0.value) }.sorted { $0.count > $1.count }
        dayCounts = days.map { ($0.key, $0.value) }.sorted { $0.day > $1.day }
    }

    nonisolated static func day(_ f: MacFoundFile) -> String { String((f.header?.capturedLocal ?? "").prefix(10)) }

    func isDuplicate(_ f: MacFoundFile) -> Bool {
        guard let existing else { return false }
        if existing.paths.contains(f.key) { return true }
        return f.size.map { existing.namesAndSizes.contains(MacImportExisting.nameAndSize(f.name, $0)) } ?? false
    }

    /// Duplicates of the visible rows (`isDuplicate`), whether or not they are excluded.
    private var duplicates: Set<String> = []
    var duplicateCount: Int { duplicates.count }

    private func indexDuplicates() {
        duplicates = existing == nil ? [] : Set(files.lazy.filter { self.isDuplicate($0) }.map(\.id))
    }

    func isExcluded(_ id: MacImage.ID) -> Bool {
        excludeDuplicates && duplicates.contains(id.image)
    }

    func file(_ id: MacImage.ID) -> MacFoundFile? { byPath[id.image].map { files[$0] } }

    func refreshRows() {
        let probe = FilmLabImportProbe.shared
        let started = probe.map { _ in ProcessInfo.processInfo.systemUptime }
        defer { if let started { probe?.measuredRows(since: started) } }
        rows = files.filter { f in
            (formats.isEmpty || formats.contains(f.format)) && (days.isEmpty || days.contains(Self.day(f)))
        }.compactMap { rowCache[$0.url.path] }
        rowsRevision &+= 1
        browser.selection.formIntersection(Set(rows.map(\.id)))
    }

    /// A found file's row id in the grid (the selection's, the checks').
    nonisolated static func rowID(_ url: URL) -> MacImage.ID { .init(source: gridSource, image: url.path) }

    nonisolated static func row(_ f: MacFoundFile) -> MacImage {
        let d = f.header
        let exposure = Self.exposureText(d)
        return MacImage(
            id: Self.rowID(f.url), url: f.url, fileName: f.name, kind: f.kind,
            capturedLocal: d?.capturedLocal, captureDate: CatalogSourcesStore.wallClock(d?.capturedLocal), rating: 0, colorLabel: nil,
            cameraMake: d?.cameraMake, cameraModel: d?.cameraModel, lens: d?.lens, exposure: exposure,
            pixelSize: d?.width.flatMap { w in d?.height.map { PixelSize(width: w, height: $0) } },
            isOffline: false, isTrashed: false, isRemoved: false, fromCaptureOne: false, primaryVariant: nil,
            variantCount: 1, develop: nil)
    }

    /// "1/250 s · f/5.6 · ISO 100", as the library's rows say it (`CatalogSourcesStore.exposureText`).
    nonisolated static func exposureText(_ d: LibraryDescription?) -> String? {
        guard let d else { return nil }
        var parts: [String] = []
        if let t = d.shutter, t > 0 { parts.append(t < 1 ? "1/\(Int((1 / t).rounded())) s" : String(format: "%g s", (t * 10).rounded() / 10)) }
        if let f = d.aperture, f > 0 { parts.append(String(format: "f/%g", (f * 10).rounded() / 10)) }
        if let iso = d.iso, iso > 0 { parts.append("ISO \(iso)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - checked (2.4.1 E1: a user's issue, Lightroom's import check box)

    /// The pictures checked for import, apart from the selection (a user, adopted by the owner, 2026-11-16: "Like
    /// Lightroom: while previewing with the right arrow, a shortcut (Space) ticks the shown picture; Import imports
    /// all the ticked ones"). A filter keeps a hidden picture's check, and a rescan the checks of the pictures it
    /// finds again (`take(.done)` lets the others go).
    private(set) var checked: Set<MacImage.ID> = [] { didSet { checksRevision &+= 1 } }

    /// The visible rows that are checked.
    var checkedRows: [MacImage] { selectionSnapshot().checked }

    func isChecked(_ id: MacImage.ID) -> Bool { checked.contains(id) }

    /// The check box of one cell, clicked.
    func toggleCheck(_ id: MacImage.ID) {
        if checked.contains(id) { checked.remove(id) } else { checked.insert(id) }
    }

    /// Space: the pictures chosen when several are, else the one shown (`MacLibraryBrowser.primary`). If any of
    /// them is unchecked they are all checked, else all unchecked — one press never leaves them mixed.
    func toggleCheckShown() {
        let chosen = browser.selection.count > 1 ? rows.filter { browser.selection.contains($0.id) }.map(\.id)
                                                 : browser.primary(rows).map { [$0.id] } ?? []
        guard !chosen.isEmpty else { return }
        if chosen.allSatisfy(checked.contains) { checked.subtract(chosen) } else { checked.formUnion(chosen) }
    }

    func uncheckAll() { checked = [] }

    /// What the primary button imports. **Checks win**: with any visible picture checked, the checked ones,
    /// whatever is selected; else the selection; else every visible row. Never an excluded duplicate.
    private var rowsRevision = 0
    private var checksRevision = 0
    private struct SelectionSnapshot {
        let checked: [MacImage]
        let eligible: [MacImage]
        let title: String
    }
    @ObservationIgnored private var cachedSelection: SelectionSnapshot?
    @ObservationIgnored private var cachedRevision = (-1, -1, -1)

    private func selectionSnapshot() -> SelectionSnapshot {
        let revision = (rowsRevision, checksRevision, browser.selectionRevision)
        if revision == cachedRevision, let cachedSelection { return cachedSelection }
        let ticked = checked.isEmpty ? [] : rows.filter { checked.contains($0.id) }
        let selection = browser.selection
        let base = !ticked.isEmpty ? ticked : selection.isEmpty ? rows : rows.filter { selection.contains($0.id) }
        let eligible = excludeDuplicates && duplicateCount > 0 ? base.filter { !isExcluded($0.id) } : base
        let n = eligible.count.formatted()
        let title = !ticked.isEmpty ? L("Import \(n) Checked")
            : selection.isEmpty ? L("Import All (\(n))") : L("Import \(n) Selected")
        let snapshot = SelectionSnapshot(checked: ticked, eligible: eligible, title: title)
        cachedRevision = revision
        cachedSelection = snapshot
        return snapshot
    }

    var toImport: [MacImage] { selectionSnapshot().eligible }
    var importTitle: String { selectionSnapshot().title }

    // MARK: - Import To

    /// The catalogs and sessions an import may go to: SpektraLab's own, never a Capture One catalog or session
    /// (2026-11-16, `MacSource.acceptsImports`; 2.4.0 offered a Capture One catalog, into its mirror), never the app library.
    var destinations: [MacSource] { store.sources.filter(\.acceptsImports) }

    /// The selected source if it takes imports; else the most recently opened one; else a new catalog. With a
    /// Capture One catalog or session shown, that is the last SpektraLab catalog or session opened (`captureOneNote`).
    static func defaultDestination(_ store: any MacLibraryData) -> Destination {
        if let s = store.selectedSource, s.acceptsImports { return .source(s.id) }
        let recent = store.sources.filter(\.acceptsImports).max { ($0.openedAt ?? $0.addedAt) < ($1.openedAt ?? $1.addedAt) }
        return recent.map { .source($0.id) } ?? .newCatalog
    }

    /// The page's one line while a Capture One catalog or session is shown (2026-11-16): it is never a destination,
    /// so the import goes where `defaultDestination` put it; a catalog's own pictures come in by its copy.
    var captureOneNote: String? {
        switch store.selectedSource?.kind {
        case .captureOneCatalog?: L("Capture One's catalog is read-only: these import into SpektraLab. Copy to SpektraLab Catalog… brings its own pictures in.")
        case .captureOneSession?: L("Capture One's session is read-only: these import into SpektraLab.")
        default: nil
        }
    }

    var destinationSource: MacSource? {
        guard case .source(let id)? = destination else { return nil }
        return store.sources.first { $0.id == id }
    }

    /// A catalog's word, or a session's.
    var intoLibraryTitle: String {
        destinationSource?.kind == .session ? L("Copy into the Session's Capture Folder") : L("Copy into the Catalog")
    }

    /// Settings supplies the initial choice, even for a session; a temporary drop must always be copied.
    var defaultPlacement: Placement {
        picksAreCopies || importMode == .copy ? .copyToFolder : .inPlace
    }

    private func destinationChanged() {
        existingTask?.cancel()
        existing = nil
        duplicates = []
        rowsRevision &+= 1
        // Keep the page's choice. Catalog Originals is no longer offered; Capture remains a session choice.
        if placement == .intoLibrary, destinationSource?.kind != .session { usePhotoFolder() }
        if progress == nil { readExisting() }
    }

    /// The destination's files, for the duplicates: read once there is something to hold against them
    /// (`pick`), so a page opened and cancelled reads no catalog (2026-11-16).
    private func readExisting() {
        guard case .source(let id)? = destination else { loadingExisting = false; return }
        guard !picked.isEmpty else { loadingExisting = false; return }
        loadingExisting = true
        existingTask = Task { [weak self] in
            guard let self else { return }
            let found: MacImportExisting?
            if let catalog = self.store as? CatalogSourcesStore {
                if let target = catalog.sources.first(where: { $0.id == id }),
                   let handle = try? await catalog.handle(target) {
                    found = try? await Self.existingIndex(catalog.client, handle: handle)
                } else { found = nil }
            } else {
                found = try? await self.store.existingFiles(in: id)
            }
            guard !Task.isCancelled, self.destination == .source(id) else { return }
            self.existing = found ?? MacImportExisting()
            self.loadingExisting = false
            self.indexDuplicates()
            self.rowsRevision &+= 1
        }
    }

    /// Same helper query as existingFiles(in:). Build the path index on the generic
    /// executor: NSString.standardizingPath may consult the filesystem for each path.
    private nonisolated static func existingIndex(_ client: LibraryClient, handle: String) async throws -> MacImportExisting {
        var query = LibraryQuery()
        query.full = true
        query.checkFiles = false
        query.includeTrashed = true
        query.sort = .added
        var existing = MacImportExisting(), offset = 0
        while true {
            try Task.checkCancellation()
            let page = try await client.images(handle, query, offset: offset, limit: 5000)
            for image in page.images {
                existing.paths.insert(CatalogSourcesStore.key(image.path))
                if let size = image.fileSize { existing.namesAndSizes.insert(MacImportExisting.nameAndSize(image.fileName, size)) }
            }
            offset += page.images.count
            if page.images.isEmpty || offset >= page.total { return existing }
        }
    }

    /// Waits for the destination's files to be read (the check's).
    func existingRead() async { await existingTask?.value }

    /// A name for the new catalog that is not taken in its folder: "SpektraLab Catalog", "… 2", ….
    nonisolated static func freeName(_ name: String, in folder: URL) -> String {
        let fm = FileManager.default
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "FilmLab Catalog" : name
        var candidate = base, n = 1
        while fm.fileExists(atPath: folder.appending(path: candidate + ".spkcatalog").path)
                || fm.fileExists(atPath: folder.appending(path: candidate).path) {
            n += 1
            candidate = "\(base) \(n)"
        }
        return candidate
    }

    /// Why the import cannot start yet, or nil.
    var notReady: String? {
        if picked.isEmpty { return L("Choose a folder or pictures to import.") }
        if destination == nil { return L("Choose where to import to.") }
        if placement == .copyToFolder, copyFolder == nil { return L("Choose the folder to copy to.") }
        if placement == .inPlace, picksAreCopies {
            return destinationSource?.kind == .session
                ? L("These pictures came from another app: copy them into the session's Capture folder or to a folder.")
                : L("These pictures came from another app: copy them into the catalog or to a folder.")
        }
        if toImport.isEmpty { return files.isEmpty && !scanning ? L("No pictures were found.") : nil }
        return nil
    }

    var canImport: Bool { notReady == nil && !toImport.isEmpty && progress == nil && !scanning && !readingHeaders && !loadingExisting && receiving == 0 }

    // MARK: - the run

    /// Imports `images` (the button's `toImport`, or any rows of the grid). Returns the result, also kept
    /// in `result`; a failure is kept in `problem`.
    @discardableResult
    func run(_ images: [MacImage]? = nil) async -> Result? {
        guard !closed, progress == nil else { return nil }
        let asked: [MacImage] = images ?? toImport
        let chosen = asked.compactMap { self.file($0.id) }
        guard !chosen.isEmpty, let destination else { return nil }
        FilmLabImportProbe.shared?.mark("confirm", count: chosen.count)
        let t0 = ContinuousClock.now
        // Fixed for the run: the new catalog's `destination` below would otherwise reset it to that
        // catalog's default (caught by the check, 2026-10-24: a copy into a new catalog became a reference).
        let placement = self.placement
        problem = nil
        let counter = FilmLabImportProgress(total: chosen.count)
        progress = counter
        defer {
            progress = nil
            if closed { releaseInputs() }
        }
        do {
            let target: MacSource
            switch destination {
            case .source(let id):
                guard let s = store.sources.first(where: { $0.id == id }) else { throw MacLibraryError.noSource }
                target = s
            case .newCatalog:
                let folder = newCatalogFolder, name = newCatalogName
                let available = try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    return Self.freeName(name, in: folder)
                }.value
                target = try await store.newCatalog(named: available, in: folder)
                self.destination = .source(target.id)
                self.placement = placement
            }
            var out = Result(destination: target.id)
            let copyTo = placement == .copyToFolder ? copyFolder : nil
            if placement == .copyToFolder, copyTo == nil { throw MacLibraryError.notSupported("Choose the folder to copy to.") }
            let names = FilmLabCopier.Names()
            var start = 0
            var markedCopy = false
            // images.add has no interrupt inside a transaction. A folder copy already
            // completed can be registered in bulk. For references and helper copies the
            // transaction itself is the import, so only one uncompleted file is admitted.
            let limit = copyTo == nil ? 1 : Self.chunkSize
            while start < chosen.count, !counter.snapshot.cancelled {
                let chunk = chosen[start..<min(start + limit, chosen.count)]
                let items: [MacImportFile]
                if let copyTo {
                    FilmLabImportProbe.shared?.mark("copy_chunk", count: chunk.count)
                    let copied = await Self.copy(chunk, under: copyTo, names: names, counter: counter)
                    out.failed.merge(copied.failed) { _, last in last }
                    out.copied += copied.files.count
                    items = copied.files
                } else {
                    let file = chunk[chunk.startIndex]
                    items = [MacImportFile(url: file.url, header: file.header)]
                }
                start += chunk.count
                if start == chosen.count || counter.snapshot.cancelled, placement != .intoLibrary {
                    FilmLabImportProbe.shared?.mark("copy_done", count: out.copied)
                    markedCopy = true
                }
                guard !items.isEmpty else { continue }
                if copyTo != nil || out.chunks == 0 { FilmLabImportProbe.shared?.mark("catalog_add", count: items.count) }
                // Settle every completed copy, including the last short batch after Cancel.
                let r = try await store.importChunk(items, into: target.id, copyIntoLibrary: placement == .intoLibrary, album: out.album)
                if copyTo == nil { counter.advance(r.added, skipped: r.existing) }
                out.chunks += 1
                out.added += r.added
                FilmLabJPEGNotice.shared.imported(min(r.added, FilmLabJPEG.count(items.map(\.url))))
                FilmLabImportProbe.shared?.chunkAdded(r)
                out.existing += r.existing
                out.album = out.album ?? r.album
                out.failed.merge(r.failed) { _, last in last }
                out.files += items.map(\.url)
            }
            if !markedCopy { FilmLabImportProbe.shared?.mark("copy_done", count: placement == .intoLibrary ? out.added : out.copied) }
            FilmLabImportProbe.shared?.mark("opening_library", count: out.added)
            FilmLabImportProbe.shared?.watchPublication(in: target.id)
            await store.showImport(in: target.id, album: out.album)
            FilmLabImportProbe.shared?.published(source: target.id, imported: out.added,
                                                 partial: counter.snapshot.done < chosen.count || !out.failed.isEmpty)
            out.seconds = seconds(since: t0)
            result = out
            let location = copyTo?.path ?? (placement == .intoLibrary ? target.url?.path ?? target.name
                : Set(chosen.map { $0.url.deletingLastPathComponent().path }).sorted().joined(separator: " | "))
            let facts: [String: Any] = ["added": out.added, "existing": out.existing, "copied": out.copied,
                                      "where": location, "placement": placement.rawValue,
                                      "destination": target.url?.path ?? target.name,
                                      "failed": out.failed.count, "chunks": out.chunks, "seconds": out.seconds]
            Log.note(.library, "mac import: done", facts)
            FilmLabCheckArgs.importFinished(facts)
            if out.added > 0 { FilmLabTelemetry.send(.photosImported, ["count": "\(out.added)"]) }
            return out
        } catch {
            problem = error.localizedDescription
            FilmLabImportProbe.shared?.fail(error.localizedDescription)
            Log.warn(.library, "mac import: stopped", ["error": error.localizedDescription])
            return nil
        }
    }

    /// The chunk's files copied under `folder`, each at its path below the folder it was picked from, off
    /// the main thread. A name that is taken is never overwritten: "_1", "_2" are tried, as the helper does.
    nonisolated static func copy(_ chunk: ArraySlice<MacFoundFile>, under folder: URL, names: FilmLabCopier.Names,
                                 counter: FilmLabImportProgress) async -> (files: [MacImportFile], failed: [String: String]) {
        await Task.detached(priority: .userInitiated) {
            var files: [MacImportFile] = []
            var failed: [String: String] = [:]
            for f in chunk {
                if counter.snapshot.cancelled { break }
                do {
                    let wanted = folder.appending(path: f.relative, directoryHint: .notDirectory)
                    let target = try names.put(f.url, at: wanted, skipSameSize: false).url
                    files.append(MacImportFile(url: target, header: f.header))
                    counter.advance()
                } catch {
                    failed[f.url.path] = error.localizedDescription
                }
            }
            return (files, failed)
        }.value
    }

    private func seconds(since t: ContinuousClock.Instant) -> Double {
        let d = ContinuousClock.now - t
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }
}
