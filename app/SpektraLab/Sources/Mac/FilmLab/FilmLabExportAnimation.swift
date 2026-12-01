// Window geometry, export observations, column foot and launch checks.
import SwiftUI
import UIKit

/// Launch-only switches, shared by every animation entry point. Logging is independent of drawing.
enum FilmLabExportOptions {
    static let animation = !CommandLine.arguments.enumerated().contains { index, value in
        value == "--filmlab-export-animation" && index + 1 < CommandLine.arguments.count
            && CommandLine.arguments[index + 1] == "off"
    }
    static let timeLog = CommandLine.arguments.contains("--filmlab-export-time-log")
}

/// Check-only observation: no polling, and no observer/task/clock reads without the log argument.
/// `.saved` is the folder placement acknowledgement; Line.ended is earlier than the copy/rename.
@MainActor
enum FilmLabExportTimeLog {
    private static var watching = false
    private static var began: Double?
    private static var ended = false
    private static var saved: Set<Int> = []
    private static var problems: Set<Int> = []
    private static var events: Set<String> = []

    // A fast second run can replace the lines before the observer samples the first run's end.
    // The footer resets the show synchronously before MacExportRun.start, even for identical IDs.
    static func resetBatch() {
        guard FilmLabExportOptions.timeLog else { return }
        began = nil; ended = false; saved = []; problems = []; events = []
    }

    static func start() {
        guard FilmLabExportOptions.timeLog, !watching else { return }
        watching = true
        watch()
    }

    /// Called at the run's start/end before clear()/a new start can replace the observed batch.
    /// The ordinary observer still supplies intermediate file-saved times, with animation on or off.
    static func sampleNow() {
        guard FilmLabExportOptions.timeLog else { return }
        start()
        sample()
    }

    private static func quoted(_ value: String) -> String {
        String(data: (try? JSONEncoder().encode(value)) ?? Data(), encoding: .utf8) ?? "\"\""
    }

    private static func watch(changedAt: Double? = nil) {
        withObservationTracking {
            sample(changedAt: changedAt)
        } onChange: {
            let at = CACurrentMediaTime()
            Task { @MainActor in watch(changedAt: at) }
        }
    }

    private static func sample(changedAt: Double? = nil) {
        let run = MacExportRun.shared
        let lines = run.lines, running = run.isRunning
        guard !lines.isEmpty else { return }
        if running && (began == nil || ended) {
            // The first invalidation is the assignment of the new batch's lines in start().
            began = changedAt ?? CACurrentMediaTime()
            ended = false; saved = []; problems = []; events = []
            emit("batch-began pictures=\(lines.count)", at: began)
        }
        guard began != nil, !ended else { return }
        var counts = ["saved": 0, "failed": 0, "notSaved": 0, "stopped": 0, "leftOut": 0]
        for line in lines {
            if case .saved(let url) = line.state {
                counts["saved", default: 0] += 1
                if saved.insert(line.id).inserted { emit("file-saved index=\(line.id + 1) name=\(quoted(url.lastPathComponent))") }
                continue
            }
            let state: String, reason: String
            switch line.state {
            case .failed(let why):
                if run.serviceItems.indices.contains(line.id), case .notSaved = run.serviceItems[line.id].state {
                    state = "notSaved"
                } else { state = "failed" }
                if run.serviceItems.indices.contains(line.id), case .failed(let detail) = run.serviceItems[line.id].state, !detail.isEmpty {
                    reason = detail
                } else { reason = why }
            case .leftOut(let why): state = "leftOut"; reason = why
            case .stopped: state = "stopped"; reason = "Stopped"
            case .waiting(let why):
                guard !running else { continue }
                state = "notSaved"; reason = why.isEmpty ? "Batch ended while waiting" : why
            case .running:
                guard !running else { continue }
                state = "notSaved"; reason = "Batch ended while running"
            case .saved: continue
            }
            counts[state, default: 0] += 1
            if problems.insert(line.id).inserted {
                emit("file-problem index=\(line.id + 1) name=\(quoted(line.name)) state=\(state) reason=\(quoted(reason))")
            }
        }
        if !running {
            for (i, item) in run.serviceItems.enumerated() {
                let state: String, reason: String
                switch item.state {
                case .done: state = "done"; reason = ""
                case .failed(let why): state = "failed"; reason = why
                case .notSaved(let why): state = "notSaved"; reason = why
                case .stopped: state = "stopped"; reason = "Stopped"
                case .waiting(let why): state = "waiting"; reason = why.text
                case .running: state = "running"; reason = ""
                }
                // Snapshot only: never consume takeExport(), clear(), or touch the file system.
                emit("service-item index=\(i + 1) name=\(quoted(item.fileName)) state=\(state) file=\(item.file.map { quoted($0.absoluteString) } ?? "null") reason=\(quoted(reason))")
            }
            emit("batch-ended saved=\(counts["saved", default: 0]) failed=\(counts["failed", default: 0]) notSaved=\(counts["notSaved", default: 0]) stopped=\(counts["stopped", default: 0]) leftOut=\(counts["leftOut", default: 0]) total=\(lines.count)")
            ended = true
        }
    }

    static func animation(_ event: String) {
        guard FilmLabExportOptions.timeLog, FilmLabExportOptions.animation,
              !FilmLabExportShow.shared.demo else { return }
        sample()
        guard began != nil, events.insert(event).inserted else { return }
        emit(event)
    }

    private static func emit(_ event: String, at time: Double? = nil) {
        guard let began else { return }
        let seconds = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), max(0, (time ?? CACurrentMediaTime()) - began))
        FileHandle.standardError.write(Data("EXPORT-TIME \(seconds) \(event)\n".utf8))
    }
}

@MainActor
@Observable
final class FilmLabExportStage {
    static let shared = FilmLabExportStage()
    nonisolated static let space = "filmlab.export.page"
    var viewer: CGRect = .zero
    var trayGlobal: CGRect = .zero
    var current: LibraryFrame.ID?
    var pageCoordinates: FilmLabExportPageCoordinates?
    @ObservationIgnored weak var viewerSurface: FilmLabExportViewerSurface?
    @ObservationIgnored weak var curtainSurface: UIView?

    func source(_ id: LibraryFrame.ID, library: FrameCatalog, model: AppServices) -> FilmLabExportShow.Source? {
        guard FilmLabExportOptions.animation, let kept = library.frame(id) else { return nil }
        let frame = MacShownFrame.of(kept, model: model)
        let session = model.openSession(id)
        let edit = id == current ? (session?.shownEdit ?? frame.edit) : frame.edit
        let picture = frame.shownDevelop.map { Layer2Copies.shared.served(frame) ?? $0.picture } ?? frame.picture
        return .init(frame: frame, picture: picture, bodySeed: model.settings.bodySeed,
                     geometry: model.filmGeometry, gamut: model.settings.canvasGamut, edit: edit)
    }
}

enum FilmLabExportMotion {
    static let slow: Double = CommandLine.arguments.contains("--filmlab-motion-slow") || CommandLine.arguments.contains("--filmlab-export-slow") ? 4 : 1
    static func seconds(_ n: Double) -> Double { n * slow }
    static func fade(_ n: Double) -> Animation { .linear(duration: seconds(n)) }
    @MainActor static let freezeName = FilmLabCheckArgs.value("--filmlab-export-freeze")
    @MainActor static let freeze: Double? = FilmLabCheckArgs.value("--filmlab-export-freeze").flatMap(Double.init)
        .flatMap { $0.isFinite && $0 >= 0 ? $0 / 1000 / slow : nil }
}

/// Page-space geometry/source bridge. The window curtain owns all drawing and click interception.
@MainActor
struct FilmLabExportFlight: View {
    let current: LibraryFrame.ID
    static let calmCheck = CommandLine.arguments.contains("--filmlab-reduce-motion")
    var body: some View {
        if FilmLabExportOptions.animation {
            Color.clear
            .onGeometryChange(for: FilmLabExportPageCoordinates.self) { geo in
                // export5 (measured): `.named` here returned the global box (1376 wide, y 90.9), giving scale 1 and a
                // start ~85 pt too high. The page's own units are the overlay's size (interfaceScaled: 0.8 of global).
                .init(frameID: current, space: .init(local: CGRect(origin: .zero, size: geo.size),
                                                   global: geo.frame(in: .global)))
            } action: { FilmLabExportStage.shared.pageCoordinates = $0 }
            .onChange(of: current, initial: true) { _, value in FilmLabExportStage.shared.current = value }
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

// MARK: - pinned foot (fixed height, reserved folder slot)

@MainActor
struct FilmLabExportTray: View {
    private var show: FilmLabExportShow { .shared }
    var body: some View {
        if FilmLabExportOptions.animation { content }
        else {
            VStack(alignment: .leading, spacing: 4) {
                let run = MacExportRun.shared
                if run.isRunning {
                    Text("\(run.saved) / \(run.lines.count)").monospacedDigit()
                } else {
                    Text(FilmLabExportResult.text(saved: run.saved, problems: run.problems.count, stopped: run.wasStopped))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                    if !run.problems.isEmpty {
                        let detail = run.problems.map { $0.name + Fmt.dot + ($0.problem ?? "") }.joined(separator: Fmt.dot)
                        Text(detail).font(Theme.Font.ui(11.5)).foregroundStyle(Theme.danger)
                            .lineLimit(1).truncationMode(.middle).help(detail)
                    }
                }
            }
            .font(Theme.Font.ui(15, .medium)).foregroundStyle(Theme.text)
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            .accessibilityIdentifier("filmlab.export.tray")
        }
    }
    private var content: some View {
        HStack(spacing: 12) {
            Group {
                if show.ready, show.written > 0, let folder = show.folder, !show.demo {
                    Button { UIApplication.shared.open(folder) } label: { icon }
                        .buttonStyle(.plain).accessibilityLabel(L("Show in Finder"))
                } else { icon.accessibilityHidden(true) }
            }
            .frame(width: 30, height: 24)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
                FilmLabExportStage.shared.trayGlobal = $0
            }
            ZStack(alignment: .topLeading) {
                Text(show.total == 1 ? L("Exporting print…") : "\(show.written) / \(show.total)")
                    .font(Theme.Font.ui(15, .medium)).monospacedDigit().foregroundStyle(Theme.text)
                    .id(show.written).transition(.opacity)
                    .opacity(show.ready ? 0 : 1).accessibilityHidden(show.ready)
                if show.ready { FilmLabExportDone().transition(.opacity) }
            }
            .frame(maxWidth: .infinity, alignment: .leading).frame(height: 48, alignment: .topLeading)
            .offset(y: 14)
            // Foot cross-fades only. Stage trajectories are never SwiftUI animations.
            .animation(FilmLabExportMotion.fade(0.15), value: show.written)
            .animation(FilmLabExportMotion.fade(0.15), value: show.ready)
        }
        .frame(height: 72)
        .accessibilityElement(children: .contain).accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("filmlab.export.tray")
    }
    private var icon: some View {
        FilmLabExportFolder(count: show.ready ? show.written : 0, check: show.ready && !show.stopped && show.problems.isEmpty && show.written > 0 ? 1 : 0)
            .scaleEffect(0.25).frame(width: 30, height: 24)
            .opacity(show.ready && show.written > 0 ? 1 : 0.35)
            .animation(FilmLabExportMotion.fade(0.15), value: show.ready)
    }
}

/// The curtain and the column foot must report the same number of unwritten pictures.
@MainActor
enum FilmLabExportResult {
    static func text(saved n: Int, problems: Int, stopped: Bool) -> String {
        let summary: String
        if problems > 0 {
            let translated = L("\(n) exported, \(problems) failed")
            // The catalog is maintained by a parallel session. Keep this new key readable until
            // its translations land there; L remains the first choice once that catalog is built.
            if translated == "\(n) exported, \(problems) failed" {
                switch Language.shared.current {
                case .simplified: summary = "已导出 \(n) 张，\(problems) 张失败"
                case .traditional: summary = "已匯出 \(n) 張，\(problems) 張失敗"
                case .japanese: summary = "\(n) 枚を書き出し、\(problems) 枚が失敗"
                case .english: summary = translated
                }
            } else { summary = translated }
        } else { summary = n == 1 ? L("1 photo exported") : L("\(n) photos exported") }
        let skipped = MacExportRun.shared.offlineSkipped
        let all = skipped > 0 ? summary + Fmt.dot + L("\(skipped) disconnected, not exported") : summary
        return stopped ? L("Stopped") + Fmt.dot + all : all
    }
}

@MainActor
struct FilmLabExportDone: View {
    private var show: FilmLabExportShow { .shared }
    private var run: MacExportRun { .shared }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if show.problems.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) { title.fixedSize(); reveal }
                    VStack(alignment: .leading, spacing: 4) { title; reveal }
                }
            } else {
                HStack(spacing: 4) { title; reveal }
                // The fixed result area has two lines: summary and reason. Keep all details available on hover
                // without expanding the foot or letting another reason displace the folder.
                Text(show.problemText).font(Theme.Font.ui(11.5)).foregroundStyle(Theme.danger)
                    .lineLimit(1).truncationMode(.middle).help(show.problemText)
            }
        }
        .font(Theme.Font.ui(15, .medium))
        .foregroundStyle(Theme.text)
        .task(id: show.identity) {
            let batch = show.identity
            guard !show.stopped, show.problems.isEmpty else { return }
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, show.identity == batch, show.ready, !show.running, !run.isRunning else { return }
            withAnimation(FilmLabExportMotion.fade(0.25)) { run.reset(); show.reset() }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard show.ready, !show.running, !run.isRunning else { return }
            if show.stopped || !show.problems.isEmpty {
                withAnimation(FilmLabExportMotion.fade(0.2)) { run.reset(); show.reset() }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filmlab.export.done")
    }
    private var title: some View {
        Text(titleText).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
    }
    @ViewBuilder private var reveal: some View {
        if let folder = show.folder, show.written > 0, !show.demo {
            HStack(spacing: 4) {
                Text("·").foregroundStyle(Theme.dim)
                Button { UIApplication.shared.open(folder) } label: { Text(L("Show in Finder")) }
                    .buttonStyle(.plain).foregroundStyle(Theme.accent)
                    .accessibilityIdentifier("filmlab.export.reveal")
            }
            .fixedSize()
        }
    }
    private var titleText: String {
        FilmLabExportResult.text(saved: show.written, problems: show.failureCount, stopped: show.stopped)
    }
}

// MARK: - launch checks (kept in this owned source so no project or page-host edit is needed)

@MainActor
enum FilmLabExportCheck {
    private static var started = false
    private static var launchTask: Task<Void, Never>?
    private static var task: Task<Void, Never>?

    /// Wait for the real store, make the strip's frames, then select them as command-clicks would. No export opens
    /// the viewer or changes the pipeline. The caller waits for this before resolving the footer's batch IDs.
    static func launch(model: AppServices, current: LibraryFrame.ID?, go: @escaping @MainActor ([LibraryFrame.ID]?) -> Void) {
        FilmLabCheckCorner.startIfAsked()
        FilmLabExportTimeLog.start()
        let args = CommandLine.arguments
        let demo = args.firstIndex(of: "--filmlab-export-demo").flatMap { i in i + 1 < args.count ? Int(args[i + 1]) : nil }
        let choose = FilmLabCheckArgs.value("--filmlab-choose").flatMap(Int.init) ?? demo
        let demoIndex = args.firstIndex(of: "--filmlab-export-demo")
        guard choose != nil || demoIndex != nil || FilmLabCheckArgs.value("--filmlab-export-go") != nil else { return }
        guard !started else { return }
        started = true
        // The selection can replace the footer's frame identity. Its .task must not cancel the launch halfway
        // through making frames or waiting to press Export.
        launchTask = Task { await prepare(model: model, current: current, choose: choose, demoIndex: demoIndex, go: go) }
    }

    private static func prepare(model: AppServices, current: LibraryFrame.ID?, choose: Int?, demoIndex: Int?,
                                go: @escaping @MainActor ([LibraryFrame.ID]?) -> Void) async {
        let args = CommandLine.arguments
        let store = MacLibraryUI.store(model)
        var chosenIDs: [LibraryFrame.ID]?
        while store.images.isEmpty && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
        guard !Task.isCancelled else { started = false; return }
        if let choose, choose > 0 {
            while store.hasMore && store.images.count < choose && !Task.isCancelled { await store.loadMore() }
            let rows = Array(FilmLabRollFilterState.shared.apply(store.images, library: model.library).prefix(choose))
            if let catalog = store as? CatalogSourcesStore {
                if let made = try? await catalog.frames(for: rows.map(\.id)) {
                    chosenIDs = rows.compactMap { made.frames[$0.id] }
                }
            } else {
                chosenIDs = rows.compactMap { $0.develop?.frameID }
            }
            let browser = MacLibraryBrowser.shared
            for (i, row) in rows.enumerated() { browser.click(row.id, command: i > 0, shift: false, in: rows) }
            browser.scrollTarget = rows.first?.id
        }
        // A separate turn lets the footer receive frameIDs after the selection / frame index refresh.
        await Task.yield()
        if let i = demoIndex, i + 1 < args.count, let count = Int(args[i + 1]), count > 0 {
            let seconds = i + 2 < args.count ? Double(args[i + 2]) ?? (1.4 * Double(count)) : 1.4 * Double(count)
            guard seconds.isFinite, seconds >= 0 else { return }
            guard FilmLabExportOptions.animation else { return }
            let rows = FilmLabRollFilterState.shared.apply(store.images, library: model.library)
            var ids = chosenIDs ?? rows.compactMap { $0.develop?.frameID }.filter { model.library.frame($0) != nil }
            // Demo uses the real selected project frames prepared above, never ExportService. Missing
            // previews do not remove a batch event.
            if ids.isEmpty, let current, model.library.frame(current) != nil { ids = [current] }
            guard !ids.isEmpty else { return }
            task = Task {
                let first = await demo(count: count, seconds: seconds, ids: ids, model: model)
                if let first, let again = FilmLabCheckArgs.value("--filmlab-export-again").flatMap(Double.init),
                   again.isFinite, again >= 0, !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(again)) } catch { return }
                    let show = FilmLabExportShow.shared
                    guard !MacExportRun.shared.isRunning, !show.hasRun || show.identity == first else { return }
                    _ = await demo(count: count, seconds: seconds, ids: ids, model: model)
                }
            }
        } else if let wait = FilmLabCheckArgs.value("--filmlab-export-go").flatMap(Double.init),
                  wait.isFinite, wait >= 0, FilmLabCheckArgs.value("--filmlab-export-folder") != nil, !FilmLabCheckArgs.exportWent {
            FilmLabCheckArgs.exportWent = true
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            go(chosenIDs)
            // `--filmlab-export-again SECONDS`: the same export again SECONDS after the first has ended, i.e. during
            // the animation's end hold (a second batch must replace the old show cleanly).
            if let again = FilmLabCheckArgs.value("--filmlab-export-again").flatMap(Double.init), again.isFinite, again >= 0 {
                let run = MacExportRun.shared
                guard run.isRunning || run.isFinished else { return }
                while run.isRunning && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
                try? await Task.sleep(for: .seconds(again))
                guard !Task.isCancelled else { return }
                FileHandle.standardError.write(Data("EXPORT-AGAIN show.ready=\(FilmLabExportShow.shared.ready) exitAt=\(String(describing: FilmLabExportShow.shared.exitAt)) clock=\(FilmLabExportShow.shared.clock())\n".utf8))
                go(chosenIDs)
            }
        }
    }

    static func stop() {
        let show = FilmLabExportShow.shared
        guard show.demo else { return }
        task?.cancel(); show.requestStop(); show.finish()
    }

    private static func demo(count: Int, seconds: Double, ids: [LibraryFrame.ID], model: AppServices) async -> UUID? {
        let show = FilmLabExportShow.shared
        let fail = (FilmLabCheckArgs.value("--filmlab-export-demo-fail") ?? FilmLabCheckArgs.value("-demo-fail")).flatMap(Int.init)
        let stopAt = (FilmLabCheckArgs.value("--filmlab-export-demo-stop") ?? FilmLabCheckArgs.value("-demo-stop")).flatMap(Int.init)
        guard !ids.isEmpty else { return nil }
        show.begin(total: count, folder: URL(fileURLWithPath: "/filmlab-animation-demo", isDirectory: true), demo: true) { [weak model] index in
            guard let model else { return nil }
            return FilmLabExportStage.shared.source(ids[index % ids.count], library: model.library, model: model)
        }
        // SECONDS is the whole batch's render budget, including repeated library pictures. Use
        // absolute monotonic deadlines: 25-ms sleeps plus a busy main actor must not stretch every
        // photo's render (formerly N * SECONDS, with all scheduling delays added to every tick).
        let batch = show.identity
        let clock = ContinuousClock()
        let began = clock.now
        let perPhoto = seconds / Double(count)
        for index in 0..<count {
            guard !Task.isCancelled, show.identity == batch else { return nil }
            let id = ids[index % ids.count]
            // The batch index identifies the event; a repeated library ID only supplies the pixels.
            var line = MacExportRun.Line(id: index, frameID: id, name: model.library.frame(id)?.fileName ?? "", state: .waiting(""))
            let start = began.advanced(by: .seconds(Double(index) * perPhoto))
            let end = began.advanced(by: .seconds(Double(index + 1) * perPhoto))
            while true {
                guard !Task.isCancelled, show.identity == batch else { return nil }
                let elapsed = start.duration(to: clock.now).components
                let age = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                let fraction = perPhoto > 0 ? min(1, max(0, age / perPhoto)) : 1
                line.state = .running(RenderProgress(stage: .save, fraction: fraction))
                show.accept(line)
                if stopAt == index + 1 && fraction >= 0.5 { stop(); return nil }
                if fraction >= 1 { break }
                let wake = min(end, clock.now.advanced(by: .milliseconds(25)))
                do { try await clock.sleep(until: wake) } catch { return nil }
            }
            line.state = fail == index + 1 ? .failed(L("Could not develop")) : .saved(URL(fileURLWithPath: "/filmlab-animation-demo/\(index).jpg"))
            show.accept(line)
            await Task.yield()
        }
        guard show.identity == batch else { return nil }
        show.finish()
        return batch
    }
}
