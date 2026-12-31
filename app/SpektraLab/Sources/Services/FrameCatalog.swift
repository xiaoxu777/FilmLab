//  FrameCatalog.swift — the hub: every frame, and what the library page needs of it.
//
//  The Library is home (design/flow, B). Imports land here, and
//  join one develop queue — the same ring on the tile, the same
//  `Developing n` chip. The store holds the frames and their states; the
//  scheduler tells it when a frame's job moves (`apply`).
//
//  On a host the frames are kept on disk (`LibraryPersistence`): read at
//  launch, written a moment after a change. The simulator, the snapshot
//  harness and `--demo` hold the demo library (`DemoLibrary`) in memory.

import Foundation
import Observation
import UIKit

/// A tile observes its own frame, never the array that carries every other tile's progress.
@MainActor @Observable
final class CatalogFrameCell {
    var value: LibraryFrame?
    var hasDeveloped: Bool
    var exists: Bool
    var composite: Bool
    var presentation: LibraryFrame?
    var isBusy: Bool
    var isFavourite: Bool
    init(_ value: LibraryFrame?) {
        self.value = value; hasDeveloped = value?.developed != nil
        exists = value != nil; composite = value?.isComposite == true
        presentation = Self.presented(value)
        isBusy = value?.develop.isBusy == true; isFavourite = value?.isFavourite == true
    }
    // Pixel/crop/badge consumers need busy/not-busy, never a render's changing fraction or wait reason.
    static func presented(_ value: LibraryFrame?) -> LibraryFrame? {
        guard var frame = value else { return nil }
        if frame.develop.isBusy { frame.develop = .queued }
        return frame
    }
}

@MainActor
@Observable
final class FrameCatalog {
    enum Filter: Hashable, Sendable { case all, developing, favourites, film(String) }

    /// What an import did, said once on the library page (B3), with the stock
    /// it developed with — which can still change.
    struct ImportBanner: Equatable, Sendable {
        var imported: Int
        var developed: Int
        var frameIDs: [LibraryFrame.ID]
        var done: Bool { developed >= imported }
    }

    private(set) var frames: [LibraryFrame]
    private(set) var columnRevision = 0
    private(set) var structureRevision = 0
    private(set) var developingCount = 0
    @ObservationIgnored private var cells: [UUID: CatalogFrameCell] = [:]
    @ObservationIgnored private var busy: Set<UUID> = []
    @ObservationIgnored private var listeners: [UUID: @MainActor (UUID, LibraryFrame?, LibraryFrame?) -> Void] = [:]
    /// The frame shown large at the top of the library.
    var selectedID: LibraryFrame.ID?
    var filter: Filter = .all

    // Select (B4)
    var isSelecting = false
    var picked: Set<LibraryFrame.ID> = []
    /// What Copy Settings took (C7), pasted from Select.
    var clipboard: SettingsClip?

    // Sources (F1) and storage (F5)
    var linkedFolders: [LinkedFolder]
    var storage: StorageReport
    var importBanner: ImportBanner?
    /// Where the lists of the library's frames keep their sort, oldest first or not (a preference
    /// kept on the device).
    static let oldestFirstKey = "library.oldestFirst"

    /// "Now", for the grid's day names. The snapshot harness pins it.
    var now: () -> Date = Date.init
    /// The library on disk, where there is one.
    @ObservationIgnored var persistence: LibraryPersistence?
    /// What the app keeps on the device has just been measured (`measureStorage`).
    @ObservationIgnored var onMeasured: (() -> Void)?

    init(_ seed: DemoLibrary.Seed) {
        frames = seed.frames
        selectedID = seed.selectedID
        linkedFolders = seed.linkedFolders
        storage = seed.storage
        importBanner = seed.importBanner
        now = seed.now
        rebuildIndex()
    }

    // MARK: reading

    func frame(_ id: LibraryFrame.ID?) -> LibraryFrame? {
        guard let id else { return nil }
        if let cell = cells[id] { return cell.value }
        let cell = CatalogFrameCell(nil); cells[id] = cell
        return cell.value
    }

    func presentationFrame(_ id: UUID) -> LibraryFrame? {
        if let cell = cells[id] { return cell.presentation }
        let cell = CatalogFrameCell(nil); cells[id] = cell; return cell.presentation
    }
    func isBusyFrame(_ id: UUID) -> Bool {
        if let cell = cells[id] { return cell.isBusy }
        let cell = CatalogFrameCell(nil); cells[id] = cell; return cell.isBusy
    }
    func isFavouriteFrame(_ id: UUID) -> Bool {
        if let cell = cells[id] { return cell.isFavourite }
        let cell = CatalogFrameCell(nil); cells[id] = cell; return cell.isFavourite
    }

    func hasDeveloped(_ id: UUID) -> Bool {
        if let cell = cells[id] { return cell.hasDeveloped }
        let cell = CatalogFrameCell(nil); cells[id] = cell; return cell.hasDeveloped
    }

    /// Toolbar/menu availability observes only these flags, never pixels or fractional progress.
    func containsFrame(_ id: UUID) -> Bool {
        if let cell = cells[id] { return cell.exists }
        let cell = CatalogFrameCell(nil); cells[id] = cell; return cell.exists
    }
    func isCompositeFrame(_ id: UUID) -> Bool {
        if let cell = cells[id] { return cell.composite }
        let cell = CatalogFrameCell(nil); cells[id] = cell; return cell.composite
    }

    @discardableResult
    func observeFrames(_ body: @escaping @MainActor (UUID, LibraryFrame?, LibraryFrame?) -> Void) -> UUID {
        let token = UUID(); listeners[token] = body; return token
    }
    func removeFrameObserver(_ token: UUID) { listeners[token] = nil }

    private func publish(_ before: LibraryFrame?, _ after: LibraryFrame?) {
        guard before != after, let id = after?.id ?? before?.id else { return }
        if let cell = cells[id] {
            cell.value = after
            let presentation = CatalogFrameCell.presented(after)
            if cell.presentation != presentation { cell.presentation = presentation }
            let isBusy = after?.develop.isBusy == true, favourite = after?.isFavourite == true
            if cell.isBusy != isBusy { cell.isBusy = isBusy }
            if cell.isFavourite != favourite { cell.isFavourite = favourite }
            let developed = after?.developed != nil
            if cell.hasDeveloped != developed { cell.hasDeveloped = developed }
            if cell.exists != (after != nil) { cell.exists = after != nil }
            let composite = after?.isComposite == true
            if cell.composite != composite { cell.composite = composite }
        } else { cells[id] = CatalogFrameCell(after) }
        if after?.develop.isBusy == true { busy.insert(id) } else { busy.remove(id) }
        if developingCount != busy.count { developingCount = busy.count }
        // Fractional progress is a tile's news; it does not change any develop-column value.
        if before?.id != after?.id || before?.edit.params.filmStock != after?.edit.params.filmStock ||
            before?.develop.isBusy != after?.develop.isBusy || before?.developed?.stamp != after?.developed?.stamp ||
            before?.isFavourite != after?.isFavourite { columnRevision &+= 1 }
        if before?.id != after?.id || before?.picture.fileURL != after?.picture.fileURL || before?.variant != after?.variant {
            structureRevision &+= 1
        }
        for body in Array(listeners.values) { body(id, before, after) }
    }

    private func rebuildIndex() {
        positions = Dictionary(frames.indices.map { (frames[$0].id, $0) }, uniquingKeysWith: { a, _ in a })
        for id in Array(cells.keys) where positions[id] == nil { publish(cells[id]?.value, nil) }
        for f in frames { publish(cells[f.id]?.value, f) }
    }

    /// Maintained on structural changes. Reads and progress mutations never rebuild the whole index.
    @ObservationIgnored private var positions: [LibraryFrame.ID: Int] = [:]

    private func position(of id: LibraryFrame.ID) -> Int? {
        if let i = positions[id], frames.indices.contains(i), frames[i].id == id { return i }
        let found = frames.firstIndex { $0.id == id }
        positions = Dictionary(frames.indices.map { (frames[$0].id, $0) }, uniquingKeysWith: { a, _ in a })
        return found
    }

    var selected: LibraryFrame? { frame(selectedID) ?? frames.first }

    var isEmpty: Bool { frames.isEmpty }

    /// Frames in the one queue: the `Developing n` chip.
    var visible: [LibraryFrame] {
        switch filter {
        case .all: frames
        case .developing: frames.filter(\.develop.isBusy)
        case .favourites: frames.filter(\.isFavourite)
        case .film(let id): frames.filter { $0.edit.params.filmStock == id }
        }
    }

    /// Linked disks that are not connected, with how many frames each holds:
    /// the library says it once, above their frames (F2).
    var disconnected: [(disk: String, frames: Int)] {
        var count: [String: Int] = [:]
        for f in frames { if case .offline(let disk) = f.original { count[disk, default: 0] += 1 } }
        // The folder's own count is the truth where the demo shows only a few of its frames.
        return count.keys.sorted().map { disk in
            (disk, linkedFolders.first { $0.volume == disk }?.frameCount ?? count[disk]!)
        }
    }

    // MARK: the library on disk

    /// Reads the frames kept on disk into the library, and what the device
    /// holds. Called once, at launch, on a host.
    func load(from persistence: LibraryPersistence) {
        self.persistence = persistence
        if let stored = persistence.load() {
            frames = stored.frames.map(\.frame)
            rebuildIndex()
            selectedID = stored.selectedID ?? frames.last?.id
            // A library kept by a build from before 2026-10-09 may hold a
            // slide film still set to print on a paper: it is scanned from
            // here on (`Stock.swift`, "the film decides"). Its kept develop
            // was a print, so its stamp no longer matches and it is developed
            // again at launch (`AppServices.developStale`).
            var held = false
            for i in frames.indices {
                let edit = frames[i].edit.heldToItsFilm()
                if edit != frames[i].edit { let before = frames[i]; frames[i].edit = edit; publish(before, frames[i]); held = true }
            }
            // The folders linked before, each asked for again through its
            // bookmark: connected when it answers, and its frames away when
            // it does not (the unplugged disk of F2). Since 2026-10-21 by
            // the check *Check Again* runs too (`FolderReach`): where each
            // is, why one is away, and a frame found again by its path under
            // a folder that was renamed.
            linkedFolders = (stored.folders ?? []).map(\.folder)
            let device = FolderReach.thisDevice
            let checks = linkedFolders.map { FolderReach.check($0, holding: nil, device: device) }
            var renewed = take(checks)
            for folder in linkedFolders where folder.bookmark != nil {
                let looks = looks(of: folder)
                renewed = apply(FolderReach.survey(looks, at: reached[folder.id]?.url, volume: folder.volume), to: folder.id)
                    || renewed
            }
            // on the Mac such a frame is the Mac
            // library's (`ImportService.adoptLibraryFiles`), and its file says where it is.
            #if !targetEnvironment(macCatalyst)
            Task { await recheckLooseFiles() }
            #endif
            if renewed || held { changed() }
            watchFolders()
        }
        measureStorage()
    }

    /// A frame or a folder changed, came or went: written a moment later. Inside `batch`, once at its end.
    private func changed() {
        if batching > 0 { changedInBatch = true; return }
        persistence?.save(frames, folders: linkedFolders, selectedID: selectedID)
    }

    @ObservationIgnored private var batching = 0
    @ObservationIgnored private var changedInBatch = false

    /// Many changes, one save (2026-11-05): `save` maps every frame to its stored form on the main thread
    /// before it debounces, so a launch's catch-up over N frames, one `update` each, did N² of that.
    func batch(_ body: () -> Void) {
        batching += 1
        body()
        batching -= 1
        if batching == 0, changedInBatch { changedInBatch = false; changed() }
    }

    /// The library as it stands, written now: before files that a change has
    /// left behind are deleted (`AppServices.remove`), so that the library on
    /// disk never names a file that is gone.
    func flush() {
        persistence?.saveNow(frames, folders: linkedFolders, selectedID: selectedID)
    }

    func checkpoint() async throws {
        try await persistence?.checkpoint(frames, folders: linkedFolders, selectedID: selectedID)
    }

    /// File cleanup follows the writer's acknowledgement, never the in-memory preview swap.
    func retirePreview(_ old: DevelopedPicture, replacedBy replacement: DevelopedPicture) {
        guard let persistence, let url = old.picture.fileURL, let next = replacement.picture.fileURL else { return }
        persistence.retirePreview(url, replacedBy: next)
        changed()
    }

    /// A folder just linked, with its bookmark, joins the list — and the disk.
    /// `url`: where it was picked, whose access `ImportService` holds.
    func addFolder(_ folder: LinkedFolder, at url: URL? = nil) {
        linkedFolders.append(folder)
        if let url { reached[folder.id] = (url, false) }
        changed()
    }

    /// The list replaced whole (the first run, the demo restored): written too.
    func replaceFolders(_ folders: [LinkedFolder]) {
        linkedFolders = folders
        changed()
    }

    func setKeepsLocalCopy(_ id: LinkedFolder.ID, _ on: Bool) {
        guard let i = linkedFolders.firstIndex(where: { $0.id == id }), linkedFolders[i].keepsLocalCopy != on else { return }
        linkedFolders[i].keepsLocalCopy = on
        changed()
    }

    // MARK: the linked folders, checked (2026-10-21)

    /// Where each folder answered last, and whether the scoped access to it is this store's to let go
    /// (false: `ImportService` holds it, for a folder linked or reconnected in this session).
    @ObservationIgnored private var reached: [LinkedFolder.ID: (url: URL, mine: Bool)] = [:]
    @ObservationIgnored private var checking = false
    @ObservationIgnored private var checkAgain = false
    @ObservationIgnored private var watchers: [NSObjectProtocol] = []

    /// Where a connected folder is in this session: *Show in Files*.
    func url(of folder: LinkedFolder.ID) -> URL? { reached[folder]?.url }

    /// The library's frames from a folder.
    func frames(of folder: LinkedFolder) -> [LibraryFrame] { frames.filter { folder.holds($0.source) } }

    /// Every folder asked for again now, as at launch: connected or not, and why; where it is; and,
    /// `full`, where each of its frames' files is. A light check (`full` false: the poll while a
    /// Sources list is shown) looks at the frames only of a folder whose answer changed. A check
    /// asked for while one runs runs once more after it.
    func recheckFolders(full: Bool = true) async {
        await recheckLooseFiles()
        guard !checking else { if full { checkAgain = true }; return }
        let folders = linkedFolders.filter { $0.bookmark != nil }
        guard !folders.isEmpty else { return }
        checking = true
        defer { checking = false }
        let holding = reached.mapValues(\.url)
        let device = FolderReach.thisDevice
        let began = ContinuousClock.now
        let checks = await Task.detached(priority: .utility) {
            folders.map { FolderReach.check($0, holding: holding[$0.id], device: device) }
        }.value
        let before = Dictionary(uniqueKeysWithValues: linkedFolders.map { ($0.id, ($0.status, reached[$0.id]?.url)) })
        var write = take(checks)
        for folder in linkedFolders where folder.bookmark != nil {
            let answered = reached[folder.id]?.url
            let was = before[folder.id]
            let sameURL = switch (was?.1, answered) {
            case (nil, nil): true
            case (let a?, let b?): FolderReach.same(a, b)
            default: false
            }
            guard full || was?.0 != folder.status || !sameURL else { continue }
            let looks = looks(of: folder), volume = folder.volume
            let findings = await Task.detached(priority: .utility) {
                FolderReach.survey(looks, at: answered, volume: volume)
            }.value
            write = apply(findings, to: folder.id) || write
        }
        if write { changed() }
        let took = ContinuousClock.now - began
        // The poll's checks that found nothing new are not written: two a minute would fill the log.
        if full || write { Log.note(.library, "folders checked",["folders": folders.count, "full": full,
                                               "connected": linkedFolders.filter(\.isConnected).count,
                                               "ms": (took / .milliseconds(1) * 10).rounded() / 10]) }
        #if DEBUG
        NSLog("[folders] %@ check of %d folders in %.2f ms", full ? "full" : "light", folders.count, took / .milliseconds(1))
        #endif
        if checkAgain {
            checkAgain = false
            checking = false
            await recheckFolders(full: true)
        }
    }

    /// Asks again every 30 s while the calling page is on the screen (its `.task`): the operating system tells an app
    /// nothing when a disk is plugged in or out. Each check resolves a bookmark and opens nothing.
    func pollFolders() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            await recheckFolders(full: false)
        }
    }

    /// The folder reached again where the user picked it (*Reconnect…*): its bookmark renewed, its
    /// name and volume those of where it now is — its frames' with it — and each frame reading its
    /// file there (`findings`, by its path under the folder).
    func reconnect(_ id: LinkedFolder.ID, at url: URL, bookmark: Data?, place: FolderReach.Place,
                   findings: [FolderReach.Finding]) {
        guard let i = linkedFolders.firstIndex(where: { $0.id == id }) else { return }
        if let held = reached[id], held.mine, !FolderReach.same(held.url, url) { held.url.stopAccessingSecurityScopedResource() }
        reached[id] = (url, false)
        retarget(i, volume: place.volume, path: url.lastPathComponent)
        linkedFolders[i].kind = place.kind
        if let bookmark { linkedFolders[i].bookmark = bookmark }
        linkedFolders[i].isConnected = true
        linkedFolders[i].lost = nil
        linkedFolders[i].location = place.location
        _ = apply(findings, to: id)
        changed()
    }

    /// The folder leaves Sources (*Unlink*); its frames are `AppServices.remove`'s to take, and no file
    /// in it is touched.
    func removeFolder(_ id: LinkedFolder.ID) {
        if let held = reached.removeValue(forKey: id) {
            if held.mine { held.url.stopAccessingSecurityScopedResource() } else { ImportService.letGo(held.url) }
        }
        linkedFolders.removeAll { $0.id == id }
        changed()
    }

    /// The checks taken into the folders: whether each answered, why not, where it is, its bookmark
    /// renewed, and its new name where it was renamed on its volume. Returns whether anything kept
    /// on disk changed.
    private func take(_ checks: [FolderReach.Check]) -> Bool {
        var write = false
        for check in checks {
            guard let i = linkedFolders.firstIndex(where: { $0.id == check.id }), linkedFolders[i].bookmark != nil else {
                if check.startedAccess { check.url?.stopAccessingSecurityScopedResource() }
                continue
            }
            // The access held: the one this check began, or the one held before when it is the same place.
            if let held = reached[check.id], check.url.map({ FolderReach.same(held.url, $0) }) != true {
                if held.mine { held.url.stopAccessingSecurityScopedResource() }
                reached[check.id] = nil
            }
            if let url = check.url, check.startedAccess { reached[check.id] = (url, true) }
            else if let url = check.url, reached[check.id] == nil { reached[check.id] = (url, false) }
            let before = linkedFolders[i]
            linkedFolders[i].isConnected = check.url != nil
            linkedFolders[i].lost = check.lost
            if let fresh = check.fresh { linkedFolders[i].bookmark = fresh }
            if let place = check.place { linkedFolders[i].location = place.location }
            // Renamed where it is (a bookmark follows a rename and a move on its volume): its name
            // and its frames' follow, so the rows say what Files says.
            if let url = check.url, url.lastPathComponent != linkedFolders[i].path, !url.lastPathComponent.isEmpty {
                retarget(i, volume: linkedFolders[i].volume, path: url.lastPathComponent)
            }
            let after = linkedFolders[i]
            if after.bookmark != before.bookmark || after.location != before.location || after.path != before.path { write = true }
        }
        return write
    }

    /// A folder's frames, for the survey: those whose original the folder decides.
    private func looks(of folder: LinkedFolder) -> [FolderReach.FrameLook] {
        frames.compactMap { f in
            guard case .linkedFolder(_, let path) = f.source, folder.holds(f.source) else { return nil }
            switch f.original {
            case .available, .offline, .missing:
                return FolderReach.FrameLook(id: f.id, sourcePath: path, fileName: f.fileName, file: f.picture.fileURL)
            case .inCloud: return nil
            }
        }
    }

    /// What the survey found, in the frames and in the folder's counts. A frame whose state moved
    /// meanwhile from the three the survey looks at is left as it is. Returns whether anything kept
    /// on disk changed.
    @discardableResult
    func apply(_ findings: [FolderReach.Finding], to folderID: LinkedFolder.ID) -> Bool {
        var write = false
        for finding in findings {
            guard let i = position(of: finding.id) else { continue }
            let before = frames[i]
            switch frames[i].original {
            case .available, .offline, .missing: break
            case .inCloud: continue
            }
            if frames[i].original != finding.original { frames[i].original = finding.original; write = true }
            if let moved = finding.moved, !frames[i].isDemo { frames[i].picture = .file(moved); write = true }
            publish(before, frames[i])
        }
        if let j = linkedFolders.firstIndex(where: { $0.id == folderID }) {
            let cloud = findings.filter(\.cloudOnly).count
            let count = frames.filter { linkedFolders[j].holds($0.source) }.count
            if linkedFolders[j].isConnected, linkedFolders[j].stillInCloud != cloud { linkedFolders[j].stillInCloud = cloud; write = true }
            if linkedFolders[j].frameCount != count { linkedFolders[j].frameCount = count; write = true }
        }
        return write
    }

    /// The folder's name and volume changed, and every one of its frames' with it ("DCIM › 100RICOH"
    /// becomes "Card › 100RICOH").
    private func retarget(_ i: Int, volume: String, path: String) {
        let old = linkedFolders[i]
        guard old.volume != volume || old.path != path else { return }
        for j in frames.indices where old.holds(frames[j].source) {
            guard case .linkedFolder(_, let p) = frames[j].source else { continue }
            let before = frames[j]
            frames[j].source = .linkedFolder(disk: volume, path: path + p.dropFirst(old.path.count))
            publish(before, frames[j])
        }
        linkedFolders[i].volume = volume
        linkedFolders[i].path = path
    }

    /// Mac change . A frame the Mac library made
    /// (`ImportService.adoptLibraryFiles`: a picture of a catalog, a session or a folder opened in
    /// Develop, exported or carried) has a linked folder's kind of source and no linked folder. The
    /// launch used to mark every such frame away ("linked by a build that kept no folder") and nothing
    /// ever brought it back, so a whole library of pictures on a connected disk read *Not connected*
    /// (the owner, 2026-10-24). Its file is asked instead: there, available; gone from a disk that is
    /// here, missing; on a disk that is not mounted, away. Asked at launch and with every folder check
    /// (activation, *Check Again*, a disk mounting or ejecting). Returns whether a frame changed.
    func recheckLooseFiles() async {
        let status = FilmLabSourceStatus.shared
        #if targetEnvironment(macCatalyst)
        guard status.ready else { return }
        #endif
        let loose = frames.compactMap { f -> (UUID, URL, OriginalState, String)? in
            guard case .linkedFolder(let disk, _) = f.source, f.original != .inCloud,
                  !linkedFolders.contains(where: { $0.holds(f.source) }),
                  let url = f.picture.fileURL, !status.isTracked(url) || status.availability(url) == true else { return nil }
            return (f.id, url, f.original, disk)
        }
        guard !loose.isEmpty else { return }
        let changes = await Task.detached(priority: .utility) {
            loose.compactMap { id, url, previous, disk -> (UUID, URL, OriginalState, OriginalState)? in
                let fm = FileManager.default
                var next = OriginalState.available
                if !fm.fileExists(atPath: url.path) {
                    let volume = FilmLabSourcePath.volume(url.path)
                    next = volume.map { fm.fileExists(atPath: "/Volumes/" + $0) } == false ? .offline(disk: disk) : .missing
                }
                return next == previous ? nil : (id, url, previous, next)
            }
        }.value
        batch {
            for (id, url, before, next) in changes {
                guard let f = frame(id), f.picture.fileURL == url, f.original == before,
                      !status.isTracked(url) || status.availability(url) == true, !linkedFolders.contains(where: { $0.holds(f.source) }) else { continue }
                update(id) { $0.original = next }
            }
        }
    }

    /// The root probe owns Mac catalog frames. It never soft-removes a missing row or
    /// asks the drive about every individual picture when a volume changes.
    func applySourceAvailability(_ status: FilmLabSourceStatus) {
        batch {
            for frame in frames {
                guard case .linkedFolder(let disk, _) = frame.source, let url = frame.picture.fileURL,
                      let online = status.availability(url) else { continue }
                let next: OriginalState = online ? .available : .offline(disk: disk)
                // A readable folder does not bring back one deleted file: `recheckLooseFiles` asks the file itself.
                if online, frame.original == .missing { continue }
                if frame.original != next, frame.original != .inCloud {
                    update(frame.id) { $0.original = next }
                }
            }
        }
    }

    /// Checks again when the app comes back to the front (a disk may have been plugged in, a folder
    /// moved in Files meanwhile) and when the iCloud account changes.
    private func watchFolders() {
        guard watchers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [UIApplication.didBecomeActiveNotification, .NSUbiquityIdentityDidChange] {
            watchers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in await self?.recheckFolders() }
            })
        }
    }

    @ObservationIgnored private var storageScan: Task<Void, Never>?
    @ObservationIgnored private var storageDirty = false
    @ObservationIgnored private var lastStorageScan = Date.distantPast

    func measureStorage() {
        guard persistence != nil else { return }
        storageDirty = true
        guard storageScan == nil else { return }
        // One scan in flight, at most one start per five seconds, with a trailing scan for new writes.
        storageScan = Task { [weak self] in
            while let self, self.storageDirty {
                let delay = max(0, 5 - Date().timeIntervalSince(self.lastStorageScan))
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled else { break }
                self.storageDirty = false; self.lastStorageScan = Date()
                let previous = self.storage
                let report = await Task.detached(priority: .utility) { LibraryPersistence.storageReport(previous: previous) }.value
                self.measured(report)
            }
            self?.storageScan = nil
        }
    }

    private func measured(_ report: StorageReport) {
        // The limits are the page's to set meanwhile: only the figures are the measurement's.
        var measured = report
        measured.workingCopiesLimit = storage.workingCopiesLimit
        measured.previewCopiesLimit = storage.previewCopiesLimit
        storage = measured
        onMeasured?()
    }

    // MARK: changing

    func update(_ id: LibraryFrame.ID, _ change: (inout LibraryFrame) -> Void) {
        guard let i = position(of: id) else { return }
        let before = frames[i]
        var value = before; change(&value)
        guard value != before else { return }
        guard let live = position(of: id) else { return }
        frames[live] = value
        publish(before, value)
        // The develop state is not kept; anything else is.
        var after = value // publish can synchronously call a listener; never reuse its old array offset
        after.develop = before.develop
        if after != before { changed() }
    }

    /// Path joins take the last frame for a duplicate key. Preserve both frames and persist that precedence.
    func preferReconnectFrames(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        frames = frames.filter { !ids.contains($0.id) } + frames.filter { ids.contains($0.id) }
        positions = Dictionary(uniqueKeysWithValues: frames.indices.map { (frames[$0].id, $0) })
        structureRevision &+= 1
        changed()
    }

    func add(_ new: [LibraryFrame]) {
        var known = Set(frames.map(\.id))
        let added = new.filter { known.insert($0.id).inserted }
        guard !added.isEmpty else { return }
        frames.append(contentsOf: added)
        // Complete the batch's index before any per-frame observer can re-enter the catalog.
        positions = Dictionary(frames.indices.map { (frames[$0].id, $0) }, uniquingKeysWith: { a, _ in a })
        for f in added { if let i = position(of: f.id) { publish(nil, frames[i]) } }
        if selectedID == nil { selectedID = added.first?.id }
        changed()
        measureStorage()
    }

    func toggleFavourite(_ id: LibraryFrame.ID) { update(id) { $0.isFavourite.toggle() } }

    /// Removes frames from the library, and no file: what the app kept of them
    /// goes with them in `AppServices.remove`. Never an original in Photos or in
    /// a linked folder; a copied-in original goes with its frame.
    func remove(_ ids: Set<LibraryFrame.ID>) {
        for id in ids { publish(frame(id), nil) }
        frames.removeAll { ids.contains($0.id) }
        rebuildIndex()
        picked.subtract(ids)
        if let s = selectedID, ids.contains(s) { selectedID = frames.first?.id }
        changed()
        measureStorage()
    }

    func togglePick(_ id: LibraryFrame.ID) {
        if picked.contains(id) { picked.remove(id) } else { picked.insert(id) }
    }

    func endSelecting() { isSelecting = false; picked = [] }

    /// A frame's edit after a change made here that switched its film edge (`AppServices.cropFollowing`). Set by the app's model.
    @ObservationIgnored var cropFollows: (LibraryFrame, FrameEdit) -> FrameEdit = { $1 }

    /// Paste the clipboard onto frames: settings, not solved numbers. Returns
    /// the frames that changed, which must develop again. A frame whose
    /// paste changed Edit's layer alone (Light, Curve, Colour) is not one of
    /// them: its picture is the same develop, and its edited copy follows
    /// (`Layer2Copies`).
    @discardableResult
    /// `clip`: the clip a paste took at its press, where it lands later (the Mac's, after its frames are
    /// made); the clipboard as it is now otherwise.
    func paste(onto ids: Set<LibraryFrame.ID>, clip held: SettingsClip? = nil) -> [LibraryFrame.ID] {
        guard let clip = held ?? clipboard else { return [] }
        var changed: [LibraryFrame.ID] = []
        var any = false
        for id in ids {
            guard let i = position(of: id) else { continue }
            // A film pasted without its scan, or a paper pasted under a slide:
            // the film still decides whether there is a print. And a film's
            // size pasted from a picture of another shape is this picture's
            // length on that film, not the other's; a film edge lies along this picture.
            var pasted = clip.applied(to: frames[i].edit, picture: frames[i].originalSize).held(to: frames[i].originalSize)
            // Onto a half-frame pair: its look has no cut and no film edge of a frame's own.
            if frames[i].isPair { pasted = pasted.asPairLook }
            // A film edge pasted: this picture's own crop stays on the same part of its photograph.
            pasted = cropFollows(frames[i], pasted)
            guard pasted != frames[i].edit else { continue }
            var beside = pasted
            beside.adjustments = frames[i].edit.adjustments
            // Enable HDR develops nothing either -- but a slide's is its stretched scan (`HDRGain.sdrWire`).
            // The stored choice, not `hdr`: a frame that never chose (nil) is not one that chose off.
            if HDRGain.sdrWire(for: pasted) == HDRGain.sdrWire(for: frames[i].edit) { beside.hdrChoice = frames[i].edit.hdrChoice }
            if beside != frames[i].edit { changed.append(id) }
            let before = frames[i]
            frames[i].edit = pasted
            publish(before, frames[i])
            any = true
        }
        if any { self.changed() }
        return changed
    }

    // MARK: the scheduler's news

    /// A job moved. Canvas jobs belong to the develop page and do not put a
    /// ring on the tile; everything else is the frame's own develop. Not the Mac's
    /// full-size prefetch of Develop's neighbour (an `importDevelop` at the full tier,
    /// `MacRenderCache`): it is the page's, not the frame's picture, and its ring,
    /// or its cancel read as `.developed`, would stand for a develop that is not there.
    func apply(_ snapshot: JobSnapshot) {
        let job = snapshot.job
        if job.kind.isCanvas, case .failed = snapshot.state, let url = frame(job.frameID)?.picture.fileURL {
            Task { await FilmLabSourceStatus.shared.readFailed(url, trigger: "develop") }
        }
        guard job.kind == .shot || (job.kind == .importDevelop && job.tier != .full) else { return }
        update(job.frameID) { frame in
            switch snapshot.state {
            case .queued: frame.develop = .queued
            case .waiting(let why): frame.develop = .waiting(why)
            case .running(let p): frame.develop = .developing(progress: p.fraction)
            case .done: frame.develop = .developed
            case .cancelled: frame.develop = .developed
            case .failed(let message): frame.develop = .failed(message)
            }
        }
        if case .done = snapshot.state, var banner = importBanner, banner.frameIDs.contains(job.frameID) {
            banner.developed = banner.frameIDs.filter { frame($0)?.develop == .developed }.count
            importBanner = banner
        }
    }
}
