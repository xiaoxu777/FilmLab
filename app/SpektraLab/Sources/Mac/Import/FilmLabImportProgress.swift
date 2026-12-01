// A worker checks cancellation only between files. The main actor reads one small
// snapshot ten times a second, regardless of how many files crossed that boundary.
import SwiftUI

final class FilmLabImportProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = 0
    private var imported = 0
    private var total: Int
    private var cancelled = false
    let cancelAfter: Int?

    init(total: Int = 0) {
        self.total = total
        let args = FilmLabCheckCopy.isOne ? CommandLine.arguments : []
        cancelAfter = args.firstIndex(of: "--filmlab-import-cancel-after")
            .flatMap { args.dropFirst($0 + 1).first }.flatMap(Int.init)
        if cancelAfter == 0 { cancel() }
    }

    var snapshot: (done: Int, total: Int, cancelled: Bool) {
        lock.withLock { (completed, total, cancelled) }
    }
    func setTotal(_ n: Int) { lock.withLock { total = n } }
    func cancel() { lock.withLock { cancelled = true } }
    /// A check stops on newly imported pictures. Pre-existing files still advance the displayed count.
    func advance(_ n: Int = 1, skipped: Int = 0) {
        let reachedLimit = lock.withLock {
            completed += n + skipped
            imported += n
            return cancelAfter.map { imported >= $0 } ?? false
        }
        if reachedLimit { cancel() }
    }
}

struct FilmLabImportProgressView: View {
    let progress: FilmLabImportProgress
    var showsEstimate = false
    @State private var estimate = FilmLabRateEstimate()
    @State private var done = 0
    @State private var total = 0
    @State private var cancelled = false

    var body: some View {
        VStack(alignment: .leading, spacing: MacMetric.pt(4)) {
            HStack(spacing: MacMetric.pt(8)) {
                ProgressView(value: Double(done), total: Double(max(1, total)))
                    .frame(maxWidth: MacMetric.pt(100)).tint(Theme.accent)
                Text(L("Importing \(max(total, 9999)) / \(max(total, 9999))")).hidden()
                    .overlay(alignment: .leading) { Text(L("Importing \(done) / \(total)")) }
                    .fixedSize().monospacedDigit().font(MacMetric.font(12)).foregroundStyle(Theme.secondaryText)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L("Importing \(done) / \(total)"))
                Button(L("Cancel")) { progress.cancel(); cancelled = true }
                    .disabled(cancelled).accessibilityIdentifier("filmlab.import.cancel")
            }
            if showsEstimate {
                Text(FilmLabRemainingTime.words(seconds: estimate.seconds))
                    .font(MacMetric.font(12)).foregroundStyle(Theme.secondaryText)
            }
        }
        .modifier(FilmLabImportMotion())
        .task(id: ObjectIdentifier(progress)) {
            let start = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                let state = progress.snapshot
                if done != state.done {
                    done = state.done
                    if showsEstimate {
                        estimate.sample(remaining: state.total - done, completed: done, elapsed: ProcessInfo.processInfo.systemUptime - start)
                    }
                }
                if total != state.total { total = state.total }
                if cancelled != state.cancelled { cancelled = state.cancelled }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        }
    }
}

struct FilmLabImportMotion: ViewModifier {
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        let fade = FilmLabSpring.reduced(reduce)
        content.opacity(shown ? 1 : 0)
            .scaleEffect(shown || fade ? 1 : 0.97)
            .onAppear {
                withAnimation(fade ? .easeOut(duration: 0.18) : .spring(duration: 0.32, bounce: 0.08)) { shown = true }
            }
    }
}

/// Keep the original URL (including its grant) and the directory/identity values
/// determined on a worker. Neither the sheet nor a SwiftUI getter needs to stat it.
struct FilmLabPickedURL: Sendable {
    let url: URL
    let key: String
    let directory: Bool
    let document: Bool

    static let documentExtensions: Set<String> = ["spkcatalog", "spksession", "cocatalog", "cosessiondb"]

    static func read(_ urls: [URL], documents: Bool = false) -> [Self] {
        urls.map { url in
            let directory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            let inspect = documents && (directory || documentExtensions.contains(url.pathExtension.lowercased()))
            return Self(url: url, key: url.standardizedFileURL.path, directory: directory,
                        document: inspect && MacLibraryDocuments.kind(of: url) != nil)
        }
    }

    static func release(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task.detached { for url in urls { url.stopAccessingSecurityScopedResource() } }
    }
}
