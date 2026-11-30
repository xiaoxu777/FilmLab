//  FilmLabUpdater.swift — FilmLab's own updater (round 6, update6). The owner: "我希望有专门的更新组件".
//
//  Design and sources: the notes folder's `round6/update-design.md`. In short:
//  - **Feed**: a Sparkle-format appcast (`FilmLabUpdateConfig.feed`, the GitHub release's `appcast.xml`).
//  - **When**: a few seconds after a plain launch, at most once a day; and from 检查更新 (Settings › 关于, the
//    FilmLab menu). A launch check that fails says nothing.
//  - **Trust**: the archive's bytes must carry a valid Ed25519 signature (`sparkle:edSignature`, the same check
//    Sparkle makes) for the key in `FilmLabUpdateKey`; the app inside must be FilmLab, the appcast's version, and
//    pass `codesign --verify --deep --strict`; a Developer ID build accepts only the same team's signature.
//  - **Install**: everything is checked while the app still runs. Then a small helper script waits for this app to
//    quit, swaps the two bundles with two renames in one folder (rolling back if the second fails) and opens the new
//    one. The old bundle is kept until the new process starts; a failed launch restores and reopens it.
//  - **Gift edition**: its greeting lives in its bundle; before quitting it is copied beside the app's own data
//    (`KeptGreeting/`), which `FilmLabGreeting` reads when its bundle has none. Settings (defaults) are never touched.

import Foundation
import CryptoKit
import Darwin
import Observation

/// One release in the appcast.
struct FilmLabUpdateItem: Equatable, Sendable {
    var version: String            // sparkle:shortVersionString — what people see ("2.6.0")
    var build: String              // sparkle:version — CFBundleVersion, the number compared
    var url: URL
    var length: Int64
    var signature: String          // sparkle:edSignature, base64
    var minimumSystem: String?
    var notes: [String]
}

enum FilmLabUpdateConfig {
    static let downloadPage = URL(string: "https://github.com/xiaoxu777/FilmLab/releases/latest")!
    static let feed = URL(string: "https://github.com/xiaoxu777/FilmLab/releases/latest/download/appcast.xml")!

    /// Check copies (`com.filmlab.mac.check.*`) may be pointed at a local appcast and a test key; nothing else may.
    nonisolated static var isCheckCopy: Bool {
        (Bundle.main.bundleIdentifier ?? "").hasPrefix("com.filmlab.mac.check.")
    }

    nonisolated static var feedURL: URL {
        if isCheckCopy, let s = UserDefaults.standard.string(forKey: "filmlab.update.feed"), let u = URL(string: s) { return u }
        return feed
    }

    nonisolated static var publicKey: String {
        if isCheckCopy, let k = UserDefaults.standard.string(forKey: "filmlab.update.publicKey"), !k.isEmpty { return k }
        return FilmLabUpdateKey.publicKey
    }

    /// https everywhere; plain http only to this Mac (a check's local appcast).
    nonisolated static func allowed(_ url: URL, isCheck: Bool = isCheckCopy,
                                    argPresent: Bool = forcedLaunchCheck) -> Bool {
        guard let host = url.host, !host.isEmpty else { return false }
        if url.scheme?.lowercased() == "https" { return true }
        return isCheck && argPresent && url.scheme?.lowercased() == "http"
            && ["127.0.0.1", "localhost"].contains(host.lowercased())
    }

    /// Launch arguments a check uses: `--filmlab-update-check` checks at launch despite other arguments,
    /// `--filmlab-update-yes` (check copies only) says yes to the offer as if clicked.
    nonisolated static var forcedLaunchCheck: Bool { CommandLine.arguments.contains("--filmlab-update-check") }
    nonisolated static var autoYes: Bool { isCheckCopy && CommandLine.arguments.contains("--filmlab-update-yes") }
}

// MARK: - the appcast

enum FilmLabAppcast {
    enum Failure: Error { case unreadable }

    static func parse(_ data: Data) throws -> [FilmLabUpdateItem] {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else { throw Failure.unreadable }
        return reader.items
    }

    /// The newest item this Mac can run that is newer than the running build; nil when there is none.
    static func newest(_ items: [FilmLabUpdateItem], thanBuild build: String, version: String,
                       system: String) -> FilmLabUpdateItem? {
        items.filter { item in
            if let min = item.minimumSystem, compare(system, min) < 0 { return false }
            return isNewer(item, thanBuild: build, version: version)
        }
        .max { a, b in
            let c = compare(a.build, b.build)
            return c != 0 ? c < 0 : compare(a.version, b.version) < 0
        }
    }

    static func isNewer(_ item: FilmLabUpdateItem, thanBuild build: String, version: String) -> Bool {
        let c = compare(item.build, build)
        return c > 0 || (c == 0 && compare(item.version, version) > 0)
    }

    /// Number by number; a missing part is 0 ("2.10" > "2.9", "3" > "2.9.9").
    static func compare(_ a: String, _ b: String) -> Int {
        func parts(_ v: String) -> [Int] { v.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 } }
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p < q ? -1 : 1 }
        }
        return 0
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var items: [FilmLabUpdateItem] = []
        private var inItem = false
        private var text = ""
        private var version = "", build = "", minimum: String?, notes = ""
        private var url: URL?, length: Int64 = 0, signature = ""
        private var enclosureVersion = "", enclosureBuild = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            text = ""
            if name == "item" {
                inItem = true
                version = ""; build = ""; minimum = nil; notes = ""; url = nil; length = 0; signature = ""
                enclosureVersion = ""; enclosureBuild = ""
            } else if inItem, name == "enclosure" {
                url = attributes["url"].flatMap(URL.init(string:))
                length = Int64(attributes["length"] ?? "") ?? 0
                signature = attributes["sparkle:edSignature"] ?? ""
                enclosureBuild = attributes["sparkle:version"] ?? ""
                enclosureVersion = attributes["sparkle:shortVersionString"] ?? ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(decoding: block, as: UTF8.self) }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard inItem else { return }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "sparkle:version": build = value
            case "sparkle:shortVersionString": version = value
            case "sparkle:minimumSystemVersion": minimum = value.isEmpty ? nil : value
            case "description": notes = value
            case "item":
                inItem = false
                let b = build.isEmpty ? enclosureBuild : build
                let v = version.isEmpty ? (enclosureVersion.isEmpty ? b : enclosureVersion) : version
                if let url, !b.isEmpty, !signature.isEmpty {
                    let lines = notes.split(whereSeparator: \.isNewline)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .map { $0.hasPrefix("- ") || $0.hasPrefix("• ") ? String($0.dropFirst(2)) : $0 }
                        .filter { !$0.isEmpty }
                    items.append(.init(version: v, build: b, url: url, length: length, signature: signature,
                                       minimumSystem: minimum, notes: Array(lines.prefix(8))))
                }
            default: break
            }
            text = ""
        }
    }
}

// MARK: - the updater

/// The UI owns presentation; a replacement backend owns the feed, staging and handoff to the next app.
protocol FilmLabUpdateBackend: Sendable {
    func fetch() async throws -> [FilmLabUpdateItem]
    func prepare(_ item: FilmLabUpdateItem, progress: @escaping @Sendable (Double) -> Void,
                 verifying: @escaping @Sendable () -> Void) async throws -> FilmLabUpdateStaged
    @MainActor func install(_ staged: FilmLabUpdateStaged, willQuit: @MainActor @Sendable () -> Void) async throws
    func discard(_ staged: FilmLabUpdateStaged)
}

struct FilmLabUpdateStaged: Sendable {
    let work: URL
    let app: URL
    let installed: URL
    let executable: String
}

struct FilmLabUpdateFailure: Error, CustomStringConvertible {
    let message: String
    let detail: String
    var cannotUpdateInPlace = false
    var description: String { detail }
}

struct FilmLabDefaultUpdateBackend: FilmLabUpdateBackend {
    init() { FilmLabUpdateWork.removeLeftovers() }

    func fetch() async throws -> [FilmLabUpdateItem] {
        guard !FilmLabUpdateConfig.publicKey.isEmpty else {
            throw FilmLabUpdateFailure(message: L("This version cannot update itself yet."), detail: "no public key")
        }
        let feed = FilmLabUpdateConfig.feedURL
        guard FilmLabUpdateConfig.allowed(feed) else {
            throw FilmLabUpdateFailure(message: L("The update address is not safe."), detail: "feed address not allowed")
        }
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("FilmLab/\(FilmLabUpdater.runningVersion)", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral, delegate: FilmLabUpdateRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let final = response.url, FilmLabUpdateConfig.allowed(final) else { throw URLError(.badServerResponse) }
        return try FilmLabAppcast.parse(data)
    }

    func prepare(_ item: FilmLabUpdateItem, progress: @escaping @Sendable (Double) -> Void,
                 verifying: @escaping @Sendable () -> Void) async throws -> FilmLabUpdateStaged {
        try await FilmLabUpdateInstall.prepare(item, progress: progress, verifying: verifying)
    }

    func discard(_ staged: FilmLabUpdateStaged) { FilmLabUpdateWork.remove(staged.work) }

    @MainActor func install(_ staged: FilmLabUpdateStaged, willQuit: @MainActor @Sendable () -> Void) async throws {
        var handedOff = false
        defer { if !handedOff { discard(staged) } }
        FilmLabUpdateInstall.keepGreeting()
        try FilmLabUpdateInstall.launchHelper(staged)
        handedOff = true
        willQuit()
        try? await Task.sleep(for: .milliseconds(700))
        FilmLabUpdateInstall.quitApp()
        try? await Task.sleep(for: .seconds(5))
        Log.warn(.app, "update: the app did not quit by itself; leaving")
        exit(0)
    }
}

/// Reject a downgrade to HTTP before URLSession follows it, including the archive's redirects.
class FilmLabUpdateRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map { FilmLabUpdateConfig.allowed($0) } == true ? request : nil)
    }
}

@MainActor
@Observable
final class FilmLabUpdater {
    static let shared = FilmLabUpdater()

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(FilmLabUpdateItem)
        case downloading(Double)
        case verifying
        case installing
        case failed(String)
        case cannotUpdateInPlace(String, URL)
    }

    private(set) var phase = Phase.idle
    /// What the main window shows: the launch's find, or a check from the menu (`asked`).
    var offer: FilmLabUpdateItem?
    /// A check from the menu wants an answer even when there is nothing new.
    var menuAnswer: String?
    /// The release being installed: the sheet stays up while it downloads and checks, and says what went wrong.
    var shownItem: FilmLabUpdateItem?

    @ObservationIgnored private var asked = false
    @ObservationIgnored private let backend: any FilmLabUpdateBackend
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var attempt: Task<Void, Never>?
    @ObservationIgnored private var attemptID: UUID?

    init(backend: any FilmLabUpdateBackend = FilmLabDefaultUpdateBackend(), defaults: UserDefaults = .standard) {
        self.backend = backend
        self.defaults = defaults
    }

    var downloadPage: URL? {
        if case .cannotUpdateInPlace(_, let url) = phase { return url }
        return nil
    }

    nonisolated static var runningVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }
    nonisolated static var runningBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }
    nonisolated static var systemVersion: String {
        let plist = NSDictionary(contentsOfFile: "/System/Library/CoreServices/SystemVersion.plist")
        return plist?["ProductVersion"] as? String ?? "0"
    }

    var isBusy: Bool {
        switch phase {
        case .checking, .downloading, .verifying, .installing: true
        default: false
        }
    }

    private static let lastCheckKey = "filmlab.update.lastCheck"

    /// The launch's check: a plain launch (or a check's `--filmlab-update-check`), at most once a day.
    func checkAtLaunch() {
        let args = CommandLine.arguments
        guard args.count <= 1 || FilmLabUpdateConfig.forcedLaunchCheck else { return }
        if !FilmLabUpdateConfig.forcedLaunchCheck,
           let last = defaults.object(forKey: Self.lastCheckKey) as? Date,
           Date().timeIntervalSince(last) < 24 * 3600, Date() >= last { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(FilmLabUpdateConfig.forcedLaunchCheck ? 1 : 5))
            self?.check(quiet: true)
        }
    }

    /// 检查更新 from the menu: the main window answers even when there is nothing new.
    func checkFromMenu() {
        asked = true
        check(quiet: false)
    }

    /// Check now. `quiet`: a failure is only logged (the launch's check).
    func check(quiet: Bool = false) {
        guard !isBusy else { return }
        phase = .checking
        defaults.set(Date(), forKey: Self.lastCheckKey)
        Task { [weak self] in
            guard let self else { return }
            do {
                let items = try await backend.fetch()
                if let item = FilmLabAppcast.newest(items, thanBuild: Self.runningBuild, version: Self.runningVersion,
                                                    system: Self.systemVersion) {
                    Log.note(.app, "update: found", ["version": item.version, "build": item.build])
                    phase = .available(item)
                    offer = item
                    asked = false
                    if FilmLabUpdateConfig.autoYes { install(item) }
                } else {
                    Log.note(.app, "update: up to date", ["build": Self.runningBuild])
                    phase = .upToDate
                    answerMenu(L("FilmLab is up to date."))
                }
            } catch {
                Log.warn(.app, "update: check failed", ["error": Log.words(error)])
                let message = (error as? FilmLabUpdateFailure)?.message
                    ?? L("Could not reach the update page. Try again later.")
                phase = quiet ? .idle : .failed(message)
                if !quiet { answerMenu(message) }
            }
        }
    }

    private func answerMenu(_ text: String) {
        if asked { menuAnswer = text }
        asked = false
    }

    func later() {
        guard !isBusy else { return }
        offer = nil
        shownItem = nil
        if case .available = phase { phase = .idle }
    }

    // MARK: install

    /// On the owner's yes: download, check, stage, then quit and let the helper swap and reopen.
    func install(_ item: FilmLabUpdateItem) {
        guard !isBusy else { return }
        shownItem = item
        phase = .downloading(0)
        offer = nil
        let id = UUID()
        attemptID = id
        attempt = Task { [weak self] in
            guard let self else { return }
            do {
                let staged = try await backend.prepare(item) { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.attemptID == id, case .downloading = self.phase else { return }
                        self.phase = .downloading(fraction)
                    }
                } verifying: { [weak self] in
                    Task { @MainActor in
                        guard let self, self.attemptID == id, case .downloading = self.phase else { return }
                        self.phase = .verifying
                    }
                }
                if Task.isCancelled { backend.discard(staged); throw CancellationError() }
                phase = .installing
                // AppKit refuses terminate with a sheet up; close it only after the helper has started.
                try await backend.install(staged) { [weak self] in self?.shownItem = nil }
            } catch {
                shownItem = item
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    phase = .available(item)
                } else if let failure = error as? FilmLabUpdateFailure, failure.cannotUpdateInPlace {
                    phase = .cannotUpdateInPlace(failure.message, FilmLabUpdateConfig.downloadPage)
                } else {
                    phase = .failed((error as? FilmLabUpdateFailure)?.message
                        ?? L("The update could not be downloaded. FilmLab was not changed."))
                }
                Log.warn(.app, "update: refused", ["error": String(describing: error)])
            }
            attempt = nil
            attemptID = nil
        }
    }

    func cancelDownload() {
        guard case .downloading = phase else { return }
        // Keep the attempt busy until its cancellation handler has removed the work folder.
        attempt?.cancel()
    }

}

// MARK: - download, check, stage, swap

enum FilmLabUpdateInstall {
    typealias Failure = FilmLabUpdateFailure
    typealias Staged = FilmLabUpdateStaged

    static func canUpdate(path: String, volumeReadOnly: Bool, parentWritable: Bool, appWritable: Bool) -> Bool {
        !path.contains("/AppTranslocation/") && !volumeReadOnly && parentWritable && appWritable
    }

    static func validArchive(_ bytes: Data, signature: String, publicKey: String) -> Bool {
        guard let key = Data(base64Encoded: publicKey), let sig = Data(base64Encoded: signature),
              let verifier = try? Curve25519.Signing.PublicKey(rawRepresentation: key) else { return false }
        return verifier.isValidSignature(sig, for: bytes)
    }

    static var installedApp: URL { Bundle.main.bundleURL.resolvingSymlinksInPath() }

    static func prepare(_ item: FilmLabUpdateItem, progress: @escaping @Sendable (Double) -> Void,
                        verifying: @escaping @Sendable () -> Void,
                        installed: URL = installedApp, runningBuild: String = FilmLabUpdater.runningBuild,
                        runningVersion: String = FilmLabUpdater.runningVersion,
                        publicKey: String = FilmLabUpdateConfig.publicKey,
                        registry: URL = FilmLabUpdateWork.registry,
                        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
                        transfer: @escaping @Sendable (URL, URL, @escaping @Sendable (Double) -> Void) async throws -> Void = { url, target, progress in
                            try await download(url, to: target, progress: progress)
                        })
        async throws -> Staged {
        // Recheck at the trust boundary, even if the offer was built by a different caller.
        guard FilmLabAppcast.isNewer(item, thanBuild: runningBuild, version: runningVersion) else {
            throw Failure(message: L("The update was not installed. FilmLab was not changed."), detail: "release is not newer")
        }
        try Task.checkCancellation()
        let notChanged = L("The update was not installed. FilmLab was not changed.")
        // Where the app is must be writable by this user: no password is ever asked.
        let path = installed.path
        let parent = installed.deletingLastPathComponent()
        let readOnly = (try? parent.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false
        if !canUpdate(path: path, volumeReadOnly: readOnly,
                      parentWritable: access(parent.path, W_OK) == 0, appWritable: access(path, W_OK) == 0) {
            throw Failure(message: L("FilmLab cannot update in its current location."),
                          detail: "not writable: \(path)", cannotUpdateInPlace: true)
        }
        guard FilmLabUpdateConfig.allowed(item.url) else {
            throw Failure(message: notChanged, detail: "download address not allowed: \(item.url)")
        }
        guard let key = Data(base64Encoded: publicKey), key.count == 32,
              let _ = try? Curve25519.Signing.PublicKey(rawRepresentation: key) else {
            throw Failure(message: notChanged, detail: "no public key")
        }
        guard let signature = Data(base64Encoded: item.signature), signature.count == 64 else {
            throw Failure(message: L("The downloaded file did not pass the check and was thrown away. FilmLab was not changed."),
                          detail: "malformed signature")
        }

        let fm = FileManager.default
        // On the app's own volume, so the helper's renames never copy.
        let work = try FilmLabUpdateWork.create(near: installed, registry: registry)
        var handedOff = false
        defer { if !handedOff { FilmLabUpdateWork.remove(work, registry: registry) } }
        func fail(_ message: String, _ detail: String) -> Failure {
            return Failure(message: message, detail: detail)
        }
        let archive = work.appendingPathComponent("update.zip")
        do {
            try await transfer(item.url, archive, progress)
            try Task.checkCancellation()
        } catch {
            throw fail(L("The update could not be downloaded. FilmLab was not changed."), "download: \(error)")
        }
        try Task.checkCancellation()
        verifying()
        let bad = L("The downloaded file did not pass the check and was thrown away. FilmLab was not changed.")
        let size = (try? fm.attributesOfItem(atPath: archive.path)[.size] as? NSNumber)?.int64Value ?? -1
        if item.length > 0, size != item.length { throw fail(bad, "length \(size) != \(item.length)") }
        guard let bytes = try? Data(contentsOf: archive, options: .mappedIfSafe),
              validArchive(bytes, signature: item.signature, publicKey: publicKey) else {
            throw fail(bad, "EdDSA signature does not match")
        }

        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        try? fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
        guard run("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path]).status == 0 else {
            throw fail(bad, "ditto could not unpack")
        }
        try? fm.removeItem(at: archive)
        let found = ((try? fm.contentsOfDirectory(atPath: unpacked.path)) ?? []).filter { !$0.hasPrefix(".") && $0 != "__MACOSX" }
        guard found.count == 1, found[0].hasSuffix(".app") else { throw fail(bad, "archive holds \(found)") }
        let app = unpacked.appendingPathComponent(found[0], isDirectory: true)
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        guard info["CFBundleIdentifier"] as? String == bundleIdentifier,
              info["CFBundleVersion"] as? String == item.build,
              info["CFBundleShortVersionString"] as? String == item.version else {
            throw fail(bad, "bundle id or version differs: \(info["CFBundleIdentifier"] ?? "-") \(info["CFBundleVersion"] ?? "-")")
        }
        // The new app's own code signature, and the same team as this one when this one has a team.
        guard run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]).status == 0 else {
            throw fail(bad, "codesign --verify failed")
        }
        if let team = teamIdentifier(installed) {
            guard teamMatches(running: team, candidate: teamIdentifier(app)) else {
                throw fail(bad, "new app's Team ID differs from running app")
            }
            let requirement = "=anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
            guard run("/usr/bin/codesign", ["--verify", "--strict", "-R", requirement, app.path]).status == 0 else {
                throw fail(bad, "new app is not signed by team \(team)")
            }
        } else {
            Log.note(.app, "update: running build is ad-hoc; team check skipped")
        }
        _ = run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        guard let executable = info["CFBundleExecutable"] as? String,
              !executable.isEmpty, executable == URL(fileURLWithPath: executable).lastPathComponent else {
            throw fail(bad, "missing or invalid bundle executable")
        }
        try Task.checkCancellation()
        handedOff = true
        return Staged(work: work, app: app, installed: installed, executable: executable)
    }

    /// The running app's Team ID, or nil for an ad-hoc build.
    static func teamIdentifier(_ app: URL) -> String? {
        let out = run("/usr/bin/codesign", ["-dv", "--verbose=2", app.path]).output
        return parseTeamIdentifier(out)
    }

    static func teamMatches(running: String?, candidate: String?) -> Bool {
        running == nil || running == candidate
    }

    static func parseTeamIdentifier(_ out: String) -> String? {
        guard let line = out.split(separator: "\n").first(where: { $0.hasPrefix("TeamIdentifier=") }) else { return nil }
        let team = String(line.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        return team == "not set" || team.isEmpty ? nil : team
    }

    private final class DownloadDelegate: FilmLabUpdateRedirects, URLSessionDownloadDelegate, @unchecked Sendable {
        let progress: @Sendable (Double) -> Void
        let target: URL
        var continuation: CheckedContinuation<Void, Error>?
        var moved: Error?
        init(progress: @escaping @Sendable (Double) -> Void, target: URL) { self.progress = progress; self.target = target }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                        totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
            if expected > 0 { progress(Double(written) / Double(expected)) }
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            if let http = downloadTask.response as? HTTPURLResponse,
               !(200..<300).contains(http.statusCode) || http.url.map({ !FilmLabUpdateConfig.allowed($0) }) == true {
                moved = URLError(.badServerResponse); return
            }
            do { try FileManager.default.moveItem(at: location, to: target) } catch { moved = error }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let c = continuation; continuation = nil
            if let e = error ?? moved { c?.resume(throwing: e) } else { c?.resume() }
            session.finishTasksAndInvalidate()
        }
    }

    static func download(_ url: URL, to target: URL, progress: @escaping @Sendable (Double) -> Void,
                         configuration: URLSessionConfiguration = .ephemeral) async throws {
        guard FilmLabUpdateConfig.allowed(url) else { throw URLError(.unsupportedURL) }
        let delegate = DownloadDelegate(progress: progress, target: target)
        configuration.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let cancellation = DownloadCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                delegate.continuation = c
                var request = URLRequest(url: url)
                request.setValue("FilmLab/\(FilmLabUpdater.runningVersion)", forHTTPHeaderField: "User-Agent")
                let task = session.downloadTask(with: request)
                cancellation.start(task)
            }
        } onCancel: { cancellation.cancel() }
    }

    /// Cancellation can arrive before the continuation installs its URLSession task.
    private final class DownloadCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionDownloadTask?
        private var cancelled = false
        func start(_ next: URLSessionDownloadTask) {
            lock.lock()
            task = next
            if cancelled { next.cancel() }
            next.resume()
            lock.unlock()
        }
        func cancel() {
            lock.lock()
            cancelled = true
            task?.cancel()
            lock.unlock()
        }
    }

    // MARK: gift

    /// A gift build's greeting, kept beside the app's own data, so an ordinary update keeps it.
    static var keptGreetingFolder: URL? {
        guard let id = Bundle.main.bundleIdentifier,
              let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return support.appendingPathComponent(id, isDirectory: true).appendingPathComponent("KeptGreeting", isDirectory: true)
    }

    static func keepGreeting(bundle: Bundle = .main, folder: URL? = keptGreetingFolder) {
        guard let name = bundle.object(forInfoDictionaryKey: "FilmLabGreetingName") as? String, !name.isEmpty,
              let folder else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var kept: [String: String] = ["FilmLabGreetingName": name]
        for key in ["FilmLabGreetingStyle", "FilmLabGreetingFontName", "FilmLabGreetingFontFile"] {
            if let v = bundle.object(forInfoDictionaryKey: key) as? String { kept[key] = v }
        }
        if let file = kept["FilmLabGreetingFontFile"], let font = bundle.url(forResource: file, withExtension: nil) {
            let copy = folder.appendingPathComponent(font.lastPathComponent)
            try? fm.removeItem(at: copy)
            try? fm.copyItem(at: font, to: copy)
        }
        (kept as NSDictionary).write(to: folder.appendingPathComponent("greeting.plist"), atomically: true)
        Log.note(.app, "update: kept the gift's greeting")
    }

    /// What `FilmLabGreeting` reads when its own bundle has no greeting: the kept value, or nil.
    static func keptGreeting(_ key: String, folder: URL? = keptGreetingFolder) -> String? {
        guard let folder,
              let kept = NSDictionary(contentsOf: folder.appendingPathComponent("greeting.plist")) as? [String: String] else { return nil }
        return kept[key]
    }

    /// The kept font file, for `FilmLabGreeting` to register when its bundle has none.
    static func keptGreetingFont(folder: URL? = keptGreetingFolder) -> URL? {
        guard let file = keptGreeting("FilmLabGreetingFontFile", folder: folder), let folder,
              file == URL(fileURLWithPath: file).lastPathComponent else { return nil }
        let url = folder.appendingPathComponent(file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: helper

    static var logFile: URL {
        let logs = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Logs/FilmLab", isDirectory: true)
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        return logs.appendingPathComponent(FilmLabUpdateConfig.isCheckCopy ? "update-check.log" : "update.log")
    }

    static let helperScript = #"""
    #!/bin/zsh
    # Keep the old bundle until the new process has survived its launch; renames stay on this volume.
    pid=$1 work=$2 new=$3 dest=$4 log=$5 mode=$6 executable=$7 record=$8; shift 8
    exec >>"$log" 2>&1 </dev/null
    print -r -- $$ > "$work/.filmlab-helper-pid"
    say() { print -r -- "$(date '+%Y-%m-%d %H:%M:%S') $*"; }
    cleanup() { rm -rf "$work"; rmdir "${work:h}" 2>/dev/null; rm -f "$record"; }
    reopen_old() {
      if [[ $mode == exec ]]; then
        "$dest/Contents/MacOS/$executable" "$@" &!
      else
        /usr/bin/open "$dest"
      fi
    }
    rollback() {
      # Never delete the only good bundle, even if a restore rename itself fails.
      if [[ -e $dest ]]; then
        failed="${dest:h}/.${dest:t:r}-failed-$$.app"
        if ! mv "$dest" "$failed" && ! /bin/mv "$dest" "$failed"; then
          say "update: could not move failed app aside; old app kept at $old"
          if [[ $mode == exec ]]; then "$old/Contents/MacOS/$executable" "$@" &!
          else /usr/bin/open "$old"; fi
          cleanup; exit 1
        fi
      fi
      if ! mv "$old" "$dest"; then
        # A transient rename failure must not leave the destination empty.
        /bin/mv "$old" "$dest" || /usr/bin/ditto "$old" "$dest"
      fi
      if [[ -d $dest ]]; then
        say "update: rolled back; reopening old app"
        reopen_old "$@"
      else
        say "update: restore failed; old app kept at $old"
        /usr/bin/open "$old"
      fi
      [[ -n $failed ]] && rm -rf "$failed"
      cleanup; exit 1
    }
    say "update: waiting for pid $pid to quit"
    for ((i=0; i<${FILMLAB_UPDATE_QUIT_TICKS:-600}; i++)); do
      kill -0 $pid 2>/dev/null || break; sleep 0.1
    done
    if kill -0 $pid 2>/dev/null; then say "update: the app did not quit; nothing changed"; cleanup; exit 1; fi
    old="${dest:h}/.${dest:t:r}-old-$$.app"
    if ! mv "$dest" "$old"; then
      say "update: could not move the old app aside; reopening unchanged app"
      reopen_old "$@"; cleanup; exit 1
    fi
    if ! mv "$new" "$dest"; then say "update: could not put new app in place"; rollback "$@"; fi
    if [[ $mode == exec ]]; then
      "$dest/Contents/MacOS/$executable" "$@" &
      started=$!
      sleep "${FILMLAB_UPDATE_EXEC_WAIT:-5}"
      if ! kill -0 $started 2>/dev/null; then say "update: new app exited during launch"; rollback "$@"; fi
      disown $started 2>/dev/null
    else
      if ! /usr/bin/open "$dest"; then say "update: open failed"; rollback "$@"; fi
      alive=0
      for ((i=0; i<${FILMLAB_UPDATE_OPEN_TICKS:-200}; i++)); do
        if /bin/ps -axo comm= | /usr/bin/grep -Fxq -- "$dest/Contents/MacOS/$executable"; then alive=1; break; fi
        sleep 0.1
      done
      if (( ! alive )); then say "update: new app did not start"; rollback "$@"; fi
    fi
    say "update: new app started; removing old copy"
    rm -rf "$old"
    cleanup
    say "update: reopened"
    """#

    static func launchHelper(_ staged: Staged) throws {
        let script = staged.work.appendingPathComponent("install.zsh")
        try helperScript.write(to: script, atomically: true, encoding: .utf8)
        // A check copy runs inside sandbox-exec: reopen it directly so the new one stays inside it too.
        let mode = FilmLabUpdateConfig.isCheckCopy ? "exec" : "open"
        let again = Array(CommandLine.arguments.dropFirst())
            .filter { $0 != "--filmlab-update-yes" && $0 != "--filmlab-update-check" }
        let args = [script.path, String(getpid()), staged.work.path, staged.app.path, staged.installed.path,
                    logFile.path, mode, staged.executable, FilmLabUpdateWork.record(for: staged.work).path] + (mode == "exec" ? again : [])
        guard spawnDetached("/bin/zsh", args) else {
            FilmLabUpdateWork.remove(staged.work)
            throw Failure(message: L("The update was not installed. FilmLab was not changed."), detail: "helper did not start")
        }
    }

    /// Quit the way the FilmLab menu's Quit does, so the app saves what it saves on the way out.
    @MainActor static func quitApp() {
        if let cls = NSClassFromString("NSApplication") as? NSObject.Type,
           let app = cls.value(forKey: "sharedApplication") as? NSObject {
            app.perform(NSSelectorFromString("terminate:"), with: nil)
        } else {
            exit(0)
        }
    }

    // MARK: processes (Process is unavailable in Mac Catalyst)

    @discardableResult
    static func run(_ tool: String, _ arguments: [String]) -> (status: Int32, output: String) {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return (-1, "") }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, fds[1], 1)
        posix_spawn_file_actions_adddup2(&actions, fds[1], 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        let argv = [tool] + arguments
        var cargs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, tool, &actions, &attributes, &cargs, environ)
        close(fds[1])
        guard rc == 0 else { close(fds[0]); return (-1, "") }
        let output = FileHandle(fileDescriptor: fds[0], closeOnDealloc: true).readDataToEndOfFile()
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        let code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : -1
        return (code, String(decoding: output, as: UTF8.self))
    }

    /// Start a process that outlives this app: its own session, nothing of ours inherited, not waited for.
    static func spawnDetached(_ tool: String, _ arguments: [String]) -> Bool {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for fd: Int32 in [0, 1, 2] { posix_spawn_file_actions_addopen(&actions, fd, "/dev/null", fd == 0 ? O_RDONLY : O_WRONLY, 0) }
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSID))
        let argv = [tool] + arguments
        var cargs: [UnsafeMutablePointer<CChar>?] = argv.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, tool, &actions, &attributes, &cargs, environ) == 0 else { return false }
        // Reap it if it ends while we are still here, so it never lingers as a zombie.
        Thread.detachNewThread { var s: Int32 = 0; while waitpid(pid, &s, 0) == -1 && errno == EINTR {} }
        return true
    }
}

/// A gift build's greeting as `FilmLabGreeting` reads it: the bundle's own value, else the one an update kept.
enum FilmLabKeptGreeting {
    /// `FilmLabGreetingName`, `…Style`, `…FontFile`, `…FontName`.
    static func value(_ key: String, bundle: Bundle = .main, folder: URL? = FilmLabUpdateInstall.keptGreetingFolder) -> String? {
        (bundle.object(forInfoDictionaryKey: key) as? String) ?? FilmLabUpdateInstall.keptGreeting(key, folder: folder)
    }

    /// The greeting font's file: in the bundle, else the kept copy.
    static func fontURL(_ file: String, bundle: Bundle = .main, folder: URL? = FilmLabUpdateInstall.keptGreetingFolder) -> URL? {
        bundle.url(forResource: file, withExtension: nil) ?? FilmLabUpdateInstall.keptGreetingFont(folder: folder)
    }
}

// MARK: - temporary work ownership

enum FilmLabUpdateWork {
    private struct Mark: Codable, Equatable {
        let path: String
        let pid: Int32
        let owner: UInt32
    }

    static var registry: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.filmlab.mac.local")
            .appendingPathComponent("FilmLabUpdateWork", isDirectory: true)
    }
    static let marker = ".filmlab-update-work"

    static func create(near app: URL, registry: URL = registry) throws -> URL {
        let fm = FileManager.default
        let base = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        let work = base.appendingPathComponent("FilmLabUpdate-" + UUID().uuidString, isDirectory: true)
            .resolvingSymlinksInPath()
        do {
            try fm.createDirectory(at: work, withIntermediateDirectories: false)
            try fm.createDirectory(at: registry, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(Mark(path: work.path, pid: getpid(), owner: getuid()))
            try data.write(to: work.appendingPathComponent(marker), options: .atomic)
            try data.write(to: registry.appendingPathComponent(work.lastPathComponent), options: .atomic)
            return work
        } catch {
            try? fm.removeItem(at: work)
            rmdir(base.path)
            throw error
        }
    }

    static func record(for work: URL, registry: URL = registry) -> URL {
        registry.appendingPathComponent(work.lastPathComponent)
    }

    static func remove(_ work: URL, registry: URL = registry) {
        try? FileManager.default.removeItem(at: work)
        try? FileManager.default.removeItem(at: record(for: work, registry: registry))
        // Only remove Foundation's enclosing replacement directory if it is empty.
        rmdir(work.deletingLastPathComponent().path)
    }

    static func removeLeftovers(registry: URL = registry) {
        let fm = FileManager.default
        for entry in (try? fm.contentsOfDirectory(at: registry, includingPropertiesForKeys: nil)) ?? [] {
            guard let data = try? Data(contentsOf: entry), let mark = try? JSONDecoder().decode(Mark.self, from: data),
                  mark.owner == getuid(), mark.pid > 0, kill(mark.pid, 0) != 0, errno == ESRCH else { continue }
            let work = URL(fileURLWithPath: mark.path).standardizedFileURL
            guard work.lastPathComponent == entry.lastPathComponent,
                  work.lastPathComponent.hasPrefix("FilmLabUpdate-"),
                  UUID(uuidString: String(work.lastPathComponent.dropFirst("FilmLabUpdate-".count))) != nil,
                  work.path == work.resolvingSymlinksInPath().path else { continue }
            // A new app may launch while the helper is still deciding whether to keep it.
            if let text = try? String(contentsOf: work.appendingPathComponent(".filmlab-helper-pid"), encoding: .utf8),
               let helperPID = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), helperPID > 0,
               kill(helperPID, 0) == 0 { continue }
            if !fm.fileExists(atPath: work.path) {
                try? fm.removeItem(at: entry)
                continue
            }
            guard let attributes = try? fm.attributesOfItem(atPath: work.path),
                  attributes[.type] as? FileAttributeType == .typeDirectory,
                  (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
                  (try? Data(contentsOf: work.appendingPathComponent(marker))) == data else { continue }
            remove(work, registry: registry)
        }
    }
}
