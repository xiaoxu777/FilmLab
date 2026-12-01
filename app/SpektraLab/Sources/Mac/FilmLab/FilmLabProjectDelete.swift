import SwiftUI

@MainActor @Observable
final class FilmLabProjectDelete {
    typealias Files = FilmLabProjectDeleteFiles
    static let shared = FilmLabProjectDelete()
    private var source: MacSource?
    private var index = 0
    private var token: UUID?
    private var moving = false
    private var checked = false
    private(set) var automatic = false
    private(set) var card: FilmLabShredder.Card?
    private(set) var plan: Files?
    private(set) var flight: FilmLabShredder.Flight?
    private(set) var problem: String?
    /// Reduce Motion: the grid fades out, closes the gap unseen and fades back, so no card travels.
    private(set) var veiled = false
    var busy: Bool { token != nil || problem != nil }
    var preparing: Bool { token != nil && plan == nil && !moving }
    var name: String { source?.name ?? "" }
    var importMessage: String { L("Wait for the import to finish before deleting the project.") }

    func presented(_ projects: [MacSource]) -> [MacSource] {
        guard moving, let source, !projects.contains(where: { $0.id == source.id }) else { return projects }
        var held = projects
        held.insert(source, at: min(index, held.count))
        return held
    }
    func hides(_ place: FilmLabShredder.Card) -> Bool { moving && place == card }

    private func importRunning() -> Bool {
        guard FilmLabImport.shared.run?.finished == false || FilmLabImport.shared.openingFolder || MacImportDrop.running else { return false }
        reset()
        problem = importMessage
        Self.log("moved=0 failed=1 import running")
        return true
    }

    func request(_ project: MacSource, at place: FilmLabShredder.Card, projects: [MacSource],
                 store: CatalogSourcesStore, check: Bool = false) {
        guard !busy, !importRunning(), project.kind != .appLibrary, let i = projects.firstIndex(where: { $0.id == project.id }) else { return }
        let visit = UUID()
        token = visit
        automatic = check
        if check { checked = true }
        (source, card, index) = (project, place, i)
        Task {
            let result = await Files.review(project, store: store)
            guard token == visit, !importRunning() else { return }
            plan = result
            Self.log("decision=\(result.root == nil ? "in-place" : "copied") files=\(result.count) photos=\(result.photos.count) sidecars=\(result.sidecars.count)")
            if check, let root = result.root {
                for item in result.sidecars + result.photos + result.folders {
                    let relative = item.url.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
                    Self.log("planned=\((relative.isEmpty ? "." : relative).debugDescription)")
                }
            }
        }
    }

    func confirm(store: CatalogSourcesStore, reduce: Bool, shot: FilmLabShredder.Shot?) {
        guard let agreed = plan, let source, !importRunning() else { return }
        plan = nil
        let calm = reduce || CommandLine.arguments.contains("--filmlab-reduce-motion")
        let slow = FilmLabCheckArgs.deleteSlow
        flight = shot.map { .init(shot: $0, slow: slow, reduce: calm) }
        let duration = flight?.duration ?? 0.2 * slow
        withAnimation(shot == nil ? .easeOut(duration: duration) : nil) { moving = true }
        Task {
            let animation = Task {
                do { try await Task.sleep(for: .seconds(duration)); flight = nil } catch {}
            }
            defer { animation.cancel() }
            do {
                let current = await Files.review(source, store: store)
                guard !importRunning() else { return }
                guard current == agreed, store.sources.contains(where: { $0.id == source.id && $0.path == source.path }) else {
                    throw NSError(domain: "FilmLab", code: 1, userInfo: [NSLocalizedDescriptionKey: L("The project changed. Review it again.")])
                }
                let moved = try await Task.detached(priority: .userInitiated) { try agreed.trash() }.value
                store.remove(source: source.id)
                Self.log("moved=\(moved) failed=0")
                await animation.value
                if calm {
                    withAnimation(.easeOut(duration: 0.14 * slow)) { veiled = true }
                    try await Task.sleep(for: .seconds(0.14 * slow))
                    var still = Transaction()
                    still.disablesAnimations = true
                    withTransaction(still) { reset() }
                    await Task.yield()
                    withAnimation(.easeIn(duration: 0.18 * slow)) { veiled = false }
                } else {
                    withAnimation(.spring(response: 0.4 * slow, dampingFraction: 0.86)) { reset() }
                }
            } catch {
                unveil()
                let failure = error as? Files.Failure, reason = (failure?.cause ?? error).localizedDescription
                reset()
                problem = L("Files moved to Trash: \(failure?.moved ?? 0).") + " " + reason
                ProjectCovers.shared.forget(source)
                Self.log("moved=\(failure?.moved ?? 0) failed=1 error=\(reason)")
            }
        }
    }

    func cancel() { if !moving { reset() } }
    private func reset() {
        (token, source, card, plan, flight, problem) = (nil, nil, nil, nil, nil, nil)
        moving = false
        automatic = false
    }
    private func unveil() { veiled = false }
    func checkProject(in projects: [MacSource]) -> MacSource? {
        let home = FilmLabHome.shared
        guard FilmLabCheckCopy.isOne, home.shown, !home.welcome, home.entrancePlayed, !busy, !checked,
              let name = FilmLabCheckArgs.value("--filmlab-delete-project") else { return nil }
        let matches = projects.filter { $0.name == name }
        if matches.count > 1 { checked = true; Self.log("failed=1 ambiguous project name") }
        return matches.count == 1 ? matches.first : nil
    }
    static func log(_ line: String) { FileHandle.standardError.write(Data("HOME7 DELETE \(line)\n".utf8)) }
}

extension FilmLabCheckArgs {
    static var deleteSlow: Double {
        guard let n = value("--filmlab-delete-slow").flatMap(Double.init), n.isFinite, n > 0 else { return 1 }
        return min(120, max(0.05, n))
    }
    static var deleteDelay: Double? {
        guard FilmLabCheckCopy.isOne, let n = value("--filmlab-delete-confirm").flatMap(Double.init), n.isFinite, n >= 0 else { return nil }
        return n
    }
}

struct FilmLabProjectDeleteSheet: View {
    let deletion: FilmLabProjectDelete
    let confirm: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea().onTapGesture { deletion.cancel() }
            VStack(alignment: .leading, spacing: MacMetric.pt(16)) {
                Text(deletion.problem == nil ? L("Delete “\(deletion.name)”?") : (deletion.problem == deletion.importMessage ? deletion.importMessage : L("Couldn’t delete the project")))
                    .font(MacMetric.font(20, .bold)).foregroundStyle(Theme.text)
                if deletion.problem != deletion.importMessage {
                    Text(deletion.problem ?? message).font(MacMetric.font(15))
                        .foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: MacMetric.pt(12)) {
                    Spacer()
                    CapsuleButton(title: deletion.problem == nil ? L("Cancel") : L("OK"), primary: false,
                                  height: MacMetric.pt(36), width: MacMetric.pt(104)) { deletion.cancel() }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("filmlab.delete.cancel")
                    if deletion.problem == nil {
                        Button(role: .destructive, action: confirm) {
                            Text(L("Delete Project")).font(Theme.Font.button).foregroundStyle(.white).lineLimit(1)
                                .frame(minWidth: MacMetric.pt(104)).padding(.horizontal, MacMetric.pt(8))
                                .frame(height: MacMetric.pt(36))
                                .background(CapsuleButton.shape.fill(Theme.danger))
                                .contentShape(CapsuleButton.shape)
                        }
                        .buttonStyle(PressStyle(scale: 0.98))
                        .accessibilityIdentifier("filmlab.delete.confirm")
                    }
                }
            }
            .padding(MacMetric.pt(24)).frame(maxWidth: MacMetric.pt(460))
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.popover))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.rule))
            .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
            .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
        }
        .background {
            Button(L("Cancel")) { deletion.cancel() }.keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
        }
        .onKeyPress(keys: [.return, .escape]) { _ in
            deletion.cancel()
            return .handled
        }
        .task {
            guard deletion.automatic, deletion.plan != nil, let delay = FilmLabCheckArgs.deleteDelay else { return }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            if deletion.automatic, deletion.plan != nil { confirm() }
        }
    }

    private var message: String {
        guard let plan = deletion.plan, plan.root != nil else { return L("Only the project will be deleted. The originals stay where they are.") }
        if !plan.folders.contains(where: { $0.url == plan.root }) {
            return L("The project will be deleted. Files moving to Trash: \(plan.count). Other files stay in the folder.")
        }
        if plan.sidecars.count > 0 {
            return L("The project, \(plan.photos.count) copied photos and \(plan.sidecars.count) sidecar files will move to Trash.")
        }
        if plan.photos.count == 1 { return L("The project and 1 copied photo will move to Trash.") }
        return L("The project and \(plan.photos.count) copied photos will move to Trash.")
    }
}
