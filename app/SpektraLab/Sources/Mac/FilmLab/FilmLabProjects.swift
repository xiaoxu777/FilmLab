//  FilmLabProjects.swift — projects are made on the home page, and photos are dragged into them (the owner, 2026-11-24:
//  "在我截图的这个页面来创建项目，然后可以把图拖进项目里。在这个页面弹出子弹窗。进入到项目后图库页面仅针对看图选图").
//
//  - **新建项目** (`FilmLabNewProject`, `FilmLabNewProjectSheet`): a sheet over the home page — the project's name, a
//    large place to drop photos or folders, 选择照片… for Finder's panel, copy or leave them where they are, 创建.
//    Copying makes `<photo folder>/<name>` and copies the photos in (`FilmLabImport.createProject`); leaving them makes
//    the one folder dropped the project, as it is. Loose files are always copied (a project is a folder).
//  - **Dropping** goes through the window's own drop target (`MacImportDropZone`: SwiftUI's `onDrop` misses drags'
//    ends on Catalyst, MacDropOffer.swift), which asks `FilmLabDrop` first:
//      - the sheet up: the photos join the sheet's;
//      - the home page: onto a project's card, they go into that project (the card lit while the drag is over it);
//        anywhere else, the sheet opens with them in;
//      - a project open (any mode): into that project.
//    A project takes photos if it is a folder (copied into it) or a SpektraLab catalog or session (imported into it);
//    a Capture One catalog is read-only, and a drop on its card opens the sheet instead.
//  Projects are still the library's sources: nothing about the library's format changed.

import SwiftUI
import UIKit

/// Where a drag over the window goes, while FilmLab takes it.
@MainActor
@Observable
final class FilmLabDrop {
    static let shared = FilmLabDrop()
    private init() {}

    /// The window's model, so a drop reaches the library (set by the window).
    @ObservationIgnored weak var model: AppServices?
    /// Each project card's frame on the home page, in the window's points.
    @ObservationIgnored var cards: [MacSource.ID: CGRect] = [:]
    /// The card a drag is over now, lit.
    var hover: MacSource.ID?
    /// A drag FilmLab takes is over the window.
    var over = false

    private var store: (any MacLibraryData)? { model.map(MacLibraryUI.store) }

    /// FilmLab takes this drop (else the import page does, as before): the sheet or the home page is up, or the
    /// project open takes photos.
    func routes() -> Bool {
        if FilmLabProjectDelete.shared.busy { return true } // consume the drop over the modal
        guard let store, MacImportDrop.open == nil, FilmLabImport.shared.run?.finished != false else { return false }
        if FilmLabNewProject.shared.shown || FilmLabHome.shared.shown { return !FilmLabHome.shared.welcome }
        return store.selectedSource.map(FilmLabImport.takesPhotos) ?? false
    }

    /// The drag moved to `point` (the window's points).
    func moved(to point: CGPoint) {
        over = true
        guard FilmLabHome.shared.shown, !FilmLabNewProject.shared.shown, let store else { hover = nil; return }
        let id = cards.first { $0.value.contains(point) }?.key
        let takes = id.flatMap { id in store.sources.first { $0.id == id } }.map(FilmLabImport.takesPhotos) ?? false
        let lit = takes ? id : nil
        if lit != hover { withAnimation(.easeOut(duration: 0.12)) { hover = lit } }
    }

    func left() {
        over = false
        if hover != nil { withAnimation(.easeOut(duration: 0.12)) { hover = nil } }
    }

    /// The drop: its files read (`MacImportDrop.read`), then where `routes` says.
    func perform(_ providers: [NSItemProvider], router: AppRouter) {
        let target = hover
        left()
        guard !FilmLabProjectDelete.shared.busy, let store else { return }
        Task {
            MacLibraryBrowser.shared.dropReading = providers.count
            let picks = await MacImportDrop.read(providers)
            MacLibraryBrowser.shared.dropReading = nil
            if FilmLabProjectDelete.shared.busy {
                if picks.copies { await Task.detached { MacImportDrop.discard(picks.urls) }.value }
                return
            }
            guard !picks.urls.isEmpty else { return }
            let sheet = FilmLabNewProject.shared
            if sheet.shown {
                sheet.add(picks.urls, copies: picks.copies)
            } else if FilmLabHome.shared.shown {
                if let target, let source = store.sources.first(where: { $0.id == target }) {
                    FilmLabImport.shared.add(picks.urls, copies: picks.copies, to: source, store: store)
                } else {
                    sheet.open(with: picks.urls, copies: picks.copies)
                }
            } else if let source = store.selectedSource {
                FilmLabImport.shared.add(picks.urls, copies: picks.copies, to: source, store: store)
            }
        }
    }

    /// The note while a drag is over the window outside the home page: where the photos will go.
    var note: String? {
        guard over, !FilmLabHome.shared.shown, !FilmLabNewProject.shared.shown, let source = store?.selectedSource else { return nil }
        return L("Drop to add to “\(source.name)”")
    }
}

// MARK: - 新建项目

@MainActor
@Observable
final class FilmLabNewProject {
    static let shared = FilmLabNewProject()
    private init() {}

    var shown = false
    var name = ""
    private(set) var items: [URL] = []
    private(set) var folders: Set<URL> = []
    private var temporary: Set<URL> = []
    private var pending = 0
    @ObservationIgnored private var keys: [URL: String] = [:]
    @ObservationIgnored private var known: Set<String> = []
    @ObservationIgnored private var grants: [URL] = []
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var preparation: Task<Void, Never>?

    enum Count {
        case empty, counting, known(FilmLabCopier.Size), unavailable
    }
    private(set) var count = Count.empty
    @ObservationIgnored private var counting: Task<Void, Never>?

    var allowsInPlace: Bool {
        items.isEmpty || (items.count == 1 && temporary.isEmpty && folders.contains(items[0]))
    }

    var ready: Bool { pending == 0 && !items.isEmpty }

    func open(with urls: [URL] = [], copies: Bool = false) {
        clear()
        name = Self.dateName()
        withAnimation(FilmLabSpring.select(reduce: UIAccessibility.isReduceMotionEnabled)) { shown = true }
        add(urls, copies: copies)
    }

    func add(_ urls: [URL], copies: Bool) {
        guard !urls.isEmpty else { return }
        FilmLabImportProbe.shared?.mark("project_picks", count: urls.count)
        let ticket = generation, previous = preparation
        pending += 1
        recount()
        preparation = Task {
            await previous?.value
            let (batch, access) = await Task.detached(priority: .userInitiated) {
                let access = urls.filter { $0.startAccessingSecurityScopedResource() }
                return (FilmLabPickedURL.read(urls), access)
            }.value
            guard generation == ticket else {
                FilmLabPickedURL.release(access)
                if copies { Task.detached { MacImportDrop.discard(urls) } }
                return
            }
            grants += access
            var added: [URL] = []
            for pick in batch where known.insert(pick.key).inserted {
                keys[pick.url] = pick.key
                added.append(pick.url)
                if pick.directory { folders.insert(pick.url) }
                if copies { temporary.insert(pick.url) }
            }
            items += added
            if items.count == 1, let folder = folders.first, name.isEmpty || name == Self.dateName() {
                name = folder.lastPathComponent
            }
            pending -= 1
            if pending == 0 { recount() }
        }
    }

    func waitForPicks() async { await preparation?.value }

    func remove(_ url: URL) {
        if let key = keys.removeValue(forKey: url) { known.remove(key) }
        folders.remove(url)
        items.removeAll { $0 == url }
        if temporary.remove(url) != nil { Task.detached { MacImportDrop.discard([url]) } }
        recount()
    }

    private func recount() {
        counting?.cancel()
        guard pending == 0 else { count = .counting; return }
        guard !items.isEmpty else { count = .empty; return }
        count = .counting
        counting = Task { [items, folders] in
            let size = try? await FilmLabCopier.measure(items, folders: folders)
            guard !Task.isCancelled else { return }
            count = size.map(Count.known) ?? .unavailable
        }
    }

    func takeAccessForImport() -> (grants: [URL], temporary: [URL]) {
        defer { grants = []; temporary = [] }
        return (grants, Array(temporary))
    }

    private func clear() {
        counting?.cancel()
        counting = nil
        count = .empty
        let unused = Array(temporary)
        if !unused.isEmpty { Task.detached { MacImportDrop.discard(unused) } }
        FilmLabPickedURL.release(grants)
        generation = UUID()
        preparation = nil
        grants = []
        temporary = []
        keys = [:]
        known = []
        items = []
        folders = []
        pending = 0
    }

    func close() {
        withAnimation(.easeOut(duration: 0.2)) { shown = false }
        clear()
    }

    private static func dateName() -> String {
        let f = DateFormatter()
        f.locale = Language.shared.current.locale
        f.setLocalizedDateFormatFromTemplate("yMMMd")
        return f.string(from: Date())
    }
}

/// The sheet, over the home page.
struct FilmLabNewProjectSheet: View {
    let store: any MacLibraryData
    let router: AppRouter
    @FocusState private var naming: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var checkMode: FilmLabImport.Mode?

    private var sheet: FilmLabNewProject { .shared }
    private var imports: FilmLabImport { .shared }

    var body: some View {
        @Bindable var sheet = sheet
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
                .onTapGesture { sheet.close() }
            VStack(alignment: .leading, spacing: MacMetric.pt(16)) {
                HStack {
                    Text(L("New Project")).font(MacMetric.font(18, .bold)).foregroundStyle(Theme.text)
                    Spacer()
                    Button { sheet.close() } label: {
                        Image(systemName: "xmark").font(MacMetric.font(12, .semibold)).foregroundStyle(Theme.dim)
                            .frame(width: MacMetric.pt(26), height: MacMetric.pt(26))
                            .background(Circle().fill(Theme.card))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("filmlab.newproject.close")
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(L("Cancel"))
                }
                VStack(alignment: .leading, spacing: MacMetric.pt(6)) {
                    Text(L("Name")).font(MacMetric.font(11.5, .semibold)).foregroundStyle(Theme.dim)
                    TextField(L("Project name"), text: $sheet.name)
                        .textFieldStyle(.plain)
                        .font(MacMetric.font(15, .semibold)).foregroundStyle(Theme.text)
                        .padding(.horizontal, MacMetric.pt(12)).frame(height: MacMetric.pt(36))
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field))
                        .focused($naming)
                        .accessibilityIdentifier("filmlab.newproject.name")
                }
                dropZone
                storage
                Rectangle().fill(Theme.rule).frame(height: 1)
                HStack(spacing: MacMetric.pt(12)) {
                    Label(summary, systemImage: "photo.stack")
                        .font(MacMetric.font(13)).foregroundStyle(Theme.secondaryText)
                        .lineLimit(1).monospacedDigit()
                    Spacer(minLength: 0)
                    CapsuleButton(title: L("Cancel"), primary: false, height: MacMetric.pt(36), width: MacMetric.pt(96)) {
                        sheet.close()
                    }
                    CapsuleButton(title: L("Create"), primary: sheet.ready, height: MacMetric.pt(36),
                                  width: MacMetric.pt(96), enabled: sheet.ready, action: create)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("filmlab.newproject.create")
                }
            }
            .padding(MacMetric.pt(24))
            .frame(maxWidth: MacMetric.pt(560))
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.popover))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.rule, lineWidth: 1))
            .shadow(color: .black.opacity(0.45), radius: 30, y: 12)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .transition(FilmLabSpring.reduced(reduce) ? .opacity : .scale(scale: 0.98).combined(with: .opacity))
        }
        .onAppear { if sheet.items.isEmpty { naming = true } }
        .task {
            guard let delay = FilmLabCheckArgs.value("--filmlab-newproject-toggle").flatMap(Double.init),
                  delay.isFinite, delay >= 0 else { return }
            await sheet.waitForPicks()
            do {
                try await Task.sleep(for: .seconds(delay))
                guard sheet.allowsInPlace else { return }
                checkMode = storageMode == .copy ? .inPlace : .copy
                defer { checkMode = nil }
                try await Task.sleep(for: .seconds(delay))
            } catch { return }
        }
        .task {
            guard FilmLabCheckCopy.isOne, FilmLabCheckArgs.newProjectTitle != nil, !FilmLabCheckArgs.newProjectCreated,
                  let delay = FilmLabCheckArgs.newProjectCreate else { return }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            await sheet.waitForPicks()
            guard sheet.shown, !Task.isCancelled, !FilmLabCheckArgs.newProjectCreated else { return }
            guard sheet.ready else { FilmLabImportProbe.shared?.fail("No items to create project"); return }
            FilmLabCheckArgs.newProjectCreated = true
            create()
        }
        .accessibilityIdentifier("filmlab.newproject")
    }

    /// The large place to drop photos; the files so far, and 选择照片….
    private var dropZone: some View {
        let lit = FilmLabDrop.shared.over
        return VStack(spacing: MacMetric.pt(10)) {
            if sheet.items.isEmpty {
                Image(systemName: "square.and.arrow.down.on.square").font(.system(size: MacMetric.pt(30), weight: .light))
                    .foregroundStyle(lit ? Theme.accent : Theme.dim)
                Text(L("Drag photos or folders here")).font(MacMetric.font(14, .semibold)).foregroundStyle(Theme.text)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: MacMetric.pt(4)) {
                        ForEach(sheet.items, id: \.self) { url in
                            HStack(spacing: MacMetric.pt(8)) {
                                Image(systemName: sheet.folders.contains(url) ? "folder.fill" : "photo").font(MacMetric.font(12))
                                    .foregroundStyle(sheet.folders.contains(url) ? Theme.accent : Theme.secondaryText)
                                    .frame(width: MacMetric.pt(16))
                                Text(url.lastPathComponent).font(MacMetric.font(12.5)).foregroundStyle(Theme.text)
                                    .lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                Button { sheet.remove(url) } label: {
                                    Image(systemName: "minus.circle").font(MacMetric.font(12)).foregroundStyle(Theme.dim)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L("Remove"))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: MacMetric.pt(92))
                Text(L("Drop more here to add them")).font(MacMetric.font(11)).foregroundStyle(Theme.dim)
            }
            Button {
                Task {
                    if let picked = await MacOpenPanel.choose(multiple: true) { sheet.add(picked, copies: false) }
                }
            } label: {
                Label(L("Choose Photos…"), systemImage: "folder").font(MacMetric.font(12.5, .semibold)).foregroundStyle(Theme.text)
                    .padding(.horizontal, MacMetric.pt(14)).frame(height: MacMetric.pt(28))
                    .background(Capsule().fill(Theme.card))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("filmlab.newproject.choose")
        }
        .padding(MacMetric.pt(18))
        .frame(maxWidth: .infinity, minHeight: MacMetric.pt(164))
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(lit ? Theme.accent.opacity(0.08) : Theme.well.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(lit ? Theme.accent : Theme.field, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
        .animation(.easeOut(duration: 0.15), value: lit)
    }

    private var storageMode: FilmLabImport.Mode {
        sheet.allowsInPlace ? checkMode ?? imports.mode : .copy
    }

    private var storage: some View {
        VStack(alignment: .leading, spacing: MacMetric.pt(8)) {
            HStack(spacing: MacMetric.pt(16)) {
                Text(L("Photo storage")).font(MacMetric.font(15, .semibold)).foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                SegmentedSwitch(options: [.copy, .inPlace], selection: Binding(get: { storageMode }, set: {
                    if sheet.allowsInPlace { imports.mode = $0 }
                }), title: { $0 == .copy ? L("Copy to library") : L("Keep in place") },
                                segmentWidth: MacMetric.pt(134), height: MacMetric.pt(38), size: MacMetric.pt(14),
                                disabled: sheet.allowsInPlace ? [] : [.inPlace])
                .fixedSize()
            }
            Text(storageNote).font(MacMetric.font(13)).foregroundStyle(Theme.secondaryText)
                .lineLimit(1).frame(height: MacMetric.pt(20), alignment: .leading)
                .contentTransition(.opacity)
                .animation(FilmLabSpring.fade(reduce: reduce), value: storageNote)
        }
    }

    private var storageNote: String {
        if !sheet.allowsInPlace { return L("Individual photos must be copied.") }
        return storageMode == .copy ? L("Copy originals to the library and unplug the drive.")
            : L("No extra space. Connect the drive to develop or export.")
    }

    private var summary: String {
        switch sheet.count {
        case .empty: return L("Nothing added yet")
        case .counting: return L("Counting photos…")
        case .unavailable: return L("Photo count unavailable")
        case .known(let size):
            let bytes = size.bytes.formatted(.byteCount(style: .decimal, spellsOutZero: false).locale(Language.shared.current.locale))
            return L("\(size.photos) photos · \(bytes)")
        }
    }

    private func create() {
        guard sheet.ready else { return }
        let items = sheet.items, name = sheet.name, inPlace = storageMode == .inPlace, directories = sheet.folders
        FilmLabImportProbe.shared?.mark("project_create", count: items.count)
        let access = sheet.takeAccessForImport()
        sheet.close()
        FilmLabImport.shared.createProject(named: name, items: items, inPlace: inPlace, directories: directories,
                                          grants: access.grants, temporary: access.temporary, store: store, router: router)
    }
}

/// The home page's 新建项目 button, beside 导入照片….
struct FilmLabNewProjectButton: View {
    var body: some View {
        Button { FilmLabNewProject.shared.open() } label: {
            HStack(spacing: MacMetric.pt(6)) {
                Image(systemName: "plus").font(MacMetric.font(12, .bold))
                Text(L("New Project")).font(MacMetric.font(12.5, .semibold)).fixedSize()
            }
            .foregroundStyle(Theme.text)
            .padding(.horizontal, MacMetric.pt(14))
            .frame(height: MacMetric.pt(30))
            .background(RoundedRectangle(cornerRadius: MacMetric.pt(8), style: .continuous).fill(Theme.card))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .accessibilityIdentifier("filmlab.home.new")
    }
}

/// A card the new-project's first tile: a dashed "新建项目" that also takes a drop.
struct FilmLabNewProjectCard: View {
    @State private var hovering = false
    var body: some View {
        Button { FilmLabNewProject.shared.open() } label: {
            VStack(spacing: MacMetric.pt(10)) {
                Image(systemName: "plus").font(.system(size: MacMetric.pt(26), weight: .light)).foregroundStyle(Theme.accent)
                Text(L("New Project")).font(MacMetric.font(14, .semibold)).foregroundStyle(Theme.text)
                Text(L("Drag photos onto the page, or click to choose")).font(MacMetric.font(11.5)).foregroundStyle(Theme.dim)
                    .multilineTextAlignment(.center)
            }
            .padding(MacMetric.pt(14))
            .frame(maxWidth: .infinity, minHeight: MacMetric.pt(200), maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.panel.opacity(hovering ? 0.9 : 0.55)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(hovering ? Theme.accent : Theme.field, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PressScale())
        .onHover { hovering = $0 }
        .accessibilityIdentifier("filmlab.home.newcard")
    }
}

/// While photos are dragged over an open project: "松手加入「…」", at the top of the window.
struct FilmLabDropNote: View {
    var body: some View {
        if let note = FilmLabDrop.shared.note {
            Label(note, systemImage: "plus.circle.fill")
                .font(MacMetric.font(13, .semibold)).foregroundStyle(Theme.onSelection)
                .padding(.horizontal, MacMetric.pt(16)).frame(height: MacMetric.pt(34))
                .background(Capsule().fill(Theme.accent))
                .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
                .padding(.top, MacMetric.pt(56))
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }
}
