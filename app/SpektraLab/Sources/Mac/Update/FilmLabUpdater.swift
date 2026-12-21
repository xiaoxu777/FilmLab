//  FilmLabUpdater.swift — FilmLab's own updater (round 6, update6). The owner: "我希望有专门的更新组件".
//
//  Design and sources: the notes folder's `round6/update-design.md`. In short:
//  - **Feed**: a Sparkle-format appcast, `updates.xml`, from the Hong Kong mirror or the GitHub release. 2.8.3 moved it
//    there (2026-12-21, the owner: "这个版本后的更新就不要往老设备推送了"): apps before 2.8.3 read `appcast.xml`, which
//    stays frozen at one notice that sends them to laminate.one/filmlab/update (`tools/legacy-appcast.xml`), so a later
//    release never reaches an app that cannot install it.
//  - **When**: a few seconds after a plain launch, at most once a day; and from 检查更新 (Settings › 关于, the
//    FilmLab menu). A launch check that fails says nothing.
//  - **Trust**: the archive's bytes must carry a valid Ed25519 signature (`sparkle:edSignature`, the same check
//    Sparkle makes) for one of the keys in `FilmLabUpdateKey`; the app inside must be FilmLab, the appcast's version, and
//    pass `codesign --verify --deep --strict`; a Developer ID build accepts only the same team's signature.
//  - **Install**: everything is checked while the app still runs. Then a small helper script waits for this app to
//    quit, swaps the two bundles with two renames in one folder (rolling back if the second fails) and opens the new
//    one. The old bundle is kept until the new process starts; a failed launch restores and reopens it.
//  - **Download page** (2026-12-20): FilmLab's page on laminate.one. A failed install offers it, and the appcast may
//    carry an informational item (`<sparkle:informationalUpdate/>` and a `<link>`, no enclosure) whose only button
//    opens its page: the way out when a release cannot install in place (the 2.x key, lost that month, is why).
//    Only the owner's own pages may be opened (`allowedPage`). Apps before 2.8.3 skip such an item.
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
    /// An informational item: no archive, only this page to open (`FilmLabUpdateConfig.allowedPage`).
    var page: URL? = nil
}

enum FilmLabUpdateConfig {
    static let mirror = URL(string: "https://filmlab-releases.oss-cn-hongkong.aliyuncs.com")!
    /// `updates.xml`, read by 2.8.3 and later; `appcast.xml` is the frozen notice for older apps (see the top).
    static let mirrorFeed = mirror.appendingPathComponent("updates.xml")
    /// Where people download FilmLab by hand: a failed install's button, and an informational item's default.
    /// The update page, not FilmLab's own page (2026-12-21, the owner: FilmLab's page shows "coming soon" for now and
    /// "老用户下载应该是要有一个下载的单独的界面，比方说 laminate.one/filmlab/update").
    static let downloadPage = URL(string: "https://laminate.one/filmlab/update")!
    /// GitHub's latest release, whose download folder holds each version's zip (`archiveSources`).
    static let githubReleases = URL(string: "https://github.com/xiaoxu777/FilmLab/releases/latest")!
    static let feed = URL(string: "https://github.com/xiaoxu777/FilmLab/releases/latest/download/updates.xml")!

    /// Check copies (`com.filmlab.mac.check.*`) may be pointed at a local appcast and a test key; nothing else may.
    nonisolated static var isCheckCopy: Bool {
        (Bundle.main.bundleIdentifier ?? "").hasPrefix("com.filmlab.mac.check.")
    }

    nonisolated static var feedOverride: URL? {
        guard isCheckCopy else { return nil }
        return UserDefaults.standard.string(forKey: "filmlab.update.feed").flatMap(URL.init(string:))
    }

    static func archiveSources(_ item: FilmLabUpdateItem, feedOverride: URL?) -> [URL] {
        guard feedOverride == nil, item.version.range(of: #"\A[0-9]+(\.[0-9]+){1,2}\z"#, options: .regularExpression) != nil
        else { return [item.url] }
        let path = "filmlab-v\(item.version)/FilmLab-\(item.version).zip"
        let mirrorZip = mirror.appendingPathComponent("releases/\(path)")
        let githubZip = githubReleases.deletingLastPathComponent().appendingPathComponent("download/\(path)")
        var seen = Set<URL>()
        return [mirrorZip, item.url, githubZip].filter { seen.insert($0).inserted }
    }

    /// The keys an update may be signed with (any one is enough). A check copy may name its own single test key.
    nonisolated static var publicKeys: [String] {
        if isCheckCopy, let k = UserDefaults.standard.string(forKey: "filmlab.update.publicKey"), !k.isEmpty { return [k] }
        return FilmLabUpdateKey.publicKeys
    }

    /// A page the app may open for an informational item: https, and only the owner's own sites.
    nonisolated static func allowedPage(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        switch host {
        case "laminate.one", "ericxu.me", "www.ericxu.me", mirror.host?.lowercased(): return true
        case "github.com":
            let parts = url.path.split(separator: "/")
            return parts.count >= 2 && parts[0] == "xiaoxu777" && parts[1] == "FilmLab"
        default: return false
        }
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

    static func checkCancellation(_ error: Error) throws {
        try Task.checkCancellation()
        if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
    }
}

// MARK: - the appcast

enum FilmLabAppcast {
    enum Failure: Error { case unreadable }

    static func parse(_ data: Data) throws -> [FilmLabUpdateItem] {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), parser.parserError == nil, reader.sawChannel,
              !reader.sawItem || !reader.items.isEmpty else { throw Failure.unreadable }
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
        var sawChannel = false
        var sawItem = false
        private var depth = 0, rss = false, inChannel = false
        private var inItem = false
        private var text = ""
        private var version = "", build = "", minimum: String?, notes = ""
        private var url: URL?, length: Int64 = 0, signature = ""
        private var informational = false, link: URL?
        private var enclosureVersion = "", enclosureBuild = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String]) {
            depth += 1
            if depth == 1 { rss = name == "rss" }
            if depth == 2, rss, name == "channel" { inChannel = true; sawChannel = true }
            text = ""
            if depth == 3, inChannel, name == "item" {
                inItem = true; sawItem = true
                version = ""; build = ""; minimum = nil; notes = ""; url = nil; length = 0; signature = ""
                enclosureVersion = ""; enclosureBuild = ""; informational = false; link = nil
            } else if depth == 4, inItem, name == "sparkle:informationalUpdate" {
                informational = true
            } else if depth == 4, inItem, name == "enclosure" {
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
            defer { depth -= 1 }
            if depth == 2 { inChannel = false }
            guard inItem, depth == 3 || depth == 4 else { return }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "sparkle:version": build = value
            case "sparkle:shortVersionString": version = value
            case "sparkle:minimumSystemVersion": minimum = value.isEmpty ? nil : value
            case "description": notes = value
            case "link" where depth == 4: link = URL(string: value)
            case "item" where depth == 3:
                inItem = false
                let b = build.isEmpty ? enclosureBuild : build
                let v = version.isEmpty ? (enclosureVersion.isEmpty ? b : enclosureVersion) : version
                let lines = notes.split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .map { $0.hasPrefix("- ") || $0.hasPrefix("• ") ? String($0.dropFirst(2)) : $0 }
                    .filter { !$0.isEmpty }
                if informational {
                    // No archive to check: only a page, and only one of the owner's.
                    if let link, FilmLabUpdateConfig.allowedPage(link), !b.isEmpty {
                        items.append(.init(version: v, build: b, url: link, length: 0, signature: "",
                                           minimumSystem: minimum, notes: Array(lines.prefix(8)), page: link))
                    }
                } else if let url, FilmLabUpdateConfig.allowed(url), !b.isEmpty, length > 0,
                          Data(base64Encoded: signature)?.count == 64 {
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
        try await Self.fetch()
    }

    static func fetch(publicKeys: [String] = FilmLabUpdateConfig.publicKeys, feedOverride: URL? = FilmLabUpdateConfig.feedOverride,
                      runningBuild: String = FilmLabUpdater.runningBuild, runningVersion: String = FilmLabUpdater.runningVersion,
                      system: String = FilmLabUpdater.systemVersion, configuration: URLSessionConfiguration = .ephemeral,
                      mirrorTimeout: TimeInterval = 5, githubTimeout: TimeInterval = 15) async throws -> [FilmLabUpdateItem] {
        guard publicKeys.contains(where: { !$0.isEmpty }) else {
            throw FilmLabUpdateFailure(message: L("This version cannot update itself yet."), detail: "no public key")
        }
        try Task.checkCancellation()
        if let feedOverride {
            do {
                return try await fetchFeed(feedOverride, timeout: githubTimeout, configuration: configuration)
            } catch {
                try FilmLabUpdateConfig.checkCancellation(error)
                throw error
            }
        }
        var mirrorItems: [FilmLabUpdateItem]?
        do {
            let items = try await fetchFeed(FilmLabUpdateConfig.mirrorFeed, timeout: mirrorTimeout, configuration: configuration)
            if FilmLabAppcast.newest(items, thanBuild: runningBuild, version: runningVersion, system: system) != nil {
                return items
            }
            mirrorItems = items
        } catch {
            try FilmLabUpdateConfig.checkCancellation(error)
        }
        do {
            let items = try await fetchFeed(FilmLabUpdateConfig.feed, timeout: githubTimeout, configuration: configuration)
            return items + (mirrorItems ?? [])
        } catch {
            try FilmLabUpdateConfig.checkCancellation(error)
            if let mirrorItems { return mirrorItems }
            throw error
        }
    }

    private static func fetchFeed(_ feed: URL, timeout: TimeInterval, configuration: URLSessionConfiguration)
        async throws -> [FilmLabUpdateItem] {
        try Task.checkCancellation()
        guard FilmLabUpdateConfig.allowed(feed) else {
            throw FilmLabUpdateFailure(message: L("The update address is not safe."), detail: "feed address not allowed")
        }
        var request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("FilmLab/\(FilmLabUpdater.runningVersion)", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: configuration, delegate: FilmLabUpdateRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let appcastRequest = request
        let (data, response) = try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
            // This is a wall-clock deadline, even if a server dribbles out bytes or redirects.
            group.addTask { try await session.data(for: appcastRequest) }
            group.addTask {
                try await Task.sleep(for: .seconds(timeout))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw URLError(.unknown) }
            return result
        }
        try Task.checkCancellation()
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
    let allowLocalHTTP: Bool

    init(allowLocalHTTP: Bool = FilmLabUpdateConfig.isCheckCopy && FilmLabUpdateConfig.forcedLaunchCheck) {
        self.allowLocalHTTP = allowLocalHTTP
    }

    func allows(_ url: URL) -> Bool {
        FilmLabUpdateConfig.allowed(url, isCheck: allowLocalHTTP, argPresent: allowLocalHTTP)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, allows(url),
              response.url?.scheme?.lowercased() != "https" || url.scheme?.lowercased() == "https" else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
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

    /// The page the sheet's and Settings' button opens instead of installing: where the app cannot update in place,
    /// after a failed install (whatever failed, there is a way out), and for an informational item.
    var downloadPage: URL? {
        switch phase {
        case .cannotUpdateInPlace(_, let url): return url
        case .failed where shownItem != nil: return shownItem?.page ?? FilmLabUpdateConfig.downloadPage
        case .available(let item): return item.page
        default: return nil
        }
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

    var canCancelDownload: Bool {
        switch phase {
        case .downloading, .verifying: true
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
                    if FilmLabUpdateConfig.autoYes, item.page == nil { install(item) }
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
        guard !isBusy, item.page == nil else { return }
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
                        guard let self, self.attemptID == id, case .downloading(let previous) = self.phase else { return }
                        // A fresh source has to catch up to any progress already shown.
                        self.phase = .downloading(max(previous, min(0.99, fraction)))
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
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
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
        guard canCancelDownload else { return }
        // Keep the attempt busy until its cancellation handler has removed the work folder.
        attempt?.cancel()
    }

}

// MARK: - choosing the faster source

/// One source's probe: a ranged request for the zip's first bytes, timed by the bytes that arrived, not by the first
/// response (GitHub can answer at once in mainland China and then crawl).
struct FilmLabUpdateProbe: Sendable, Equatable {
    let url: URL
    var bytes: Int64 = 0
    /// Seconds from the request to the first body bytes, and to the last bytes counted.
    var firstByte: Double?
    var lastByte: Double?
    /// All the bytes asked for arrived (or the whole, shorter, body).
    var finished = false
    var failed = false

    /// Body bytes a second once they flow; nil when nothing arrived.
    var rate: Double? {
        guard bytes > 0, let first = firstByte, let last = lastByte else { return nil }
        // Everything in one burst (a near or fast server): the pace from the request is the only measure there is.
        return last - first > 0.05 ? Double(bytes) / (last - first) : Double(bytes) / max(last, 0.001)
    }

    /// Seconds a whole download of `length` bytes would take at this pace.
    func estimate(_ length: Int64) -> Double? {
        guard let rate, rate > 0 else { return nil }
        return (firstByte ?? 0) + Double(length) / rate
    }

    var summary: String {
        let state = failed ? "failed" : finished ? "done" : "partial"
        return "\(url.host ?? "?") \(state) \(bytes) B" + (lastByte.map { String(format: " in %.2f s", $0) } ?? "")
    }
}

enum FilmLabUpdateSourceProbe {
    /// Finished probes by estimated download time; then unfinished ones by bytes received; then those that received
    /// nothing, in the given order; failed ones last. Ties keep the given order.
    static func rank(_ sources: [URL], _ probes: [FilmLabUpdateProbe], length: Int64) -> [URL] {
        func probe(_ url: URL) -> FilmLabUpdateProbe? { probes.first { $0.url == url } }
        func group(_ url: URL) -> Int {
            guard let p = probe(url), !p.failed else { return probe(url) == nil ? 2 : 3 }
            if p.finished, p.estimate(length) != nil { return 0 }
            return p.bytes > 0 ? 1 : 2
        }
        return sources.enumerated().sorted { a, b in
            let ga = group(a.element), gb = group(b.element)
            if ga != gb { return ga < gb }
            if ga == 0, let ea = probe(a.element)?.estimate(length), let eb = probe(b.element)?.estimate(length), ea != eb {
                return ea < eb
            }
            if ga == 1, let ba = probe(a.element)?.bytes, let bb = probe(b.element)?.bytes, ba != bb { return ba > bb }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Ask every source for its first `bytes` at once, for at most `limit`. A source that ignores Range is cut off at
    /// `bytes`, so a probe never fetches the whole file. Cancelling the caller stops every probe at once.
    static func measure(_ sources: [URL], bytes: Int64 = 1 << 20, limit: TimeInterval = 5,
                        configuration: URLSessionConfiguration = .ephemeral,
                        allowLocalHTTP: Bool = FilmLabUpdateConfig.isCheckCopy && FilmLabUpdateConfig.forcedLaunchCheck)
        async throws -> [FilmLabUpdateProbe] {
        try Task.checkCancellation()
        let queue = DispatchQueue(label: "FilmLab.update.probe")
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = queue
        let config = configuration.copy() as! URLSessionConfiguration
        config.timeoutIntervalForRequest = limit
        let delegate = ProbeDelegate(want: bytes, allowLocalHTTP: allowLocalHTTP)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: delegateQueue)
        defer { session.invalidateAndCancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<[FilmLabUpdateProbe], Error>) in
                queue.async {
                    delegate.begin(sources, session: session, limit: limit, queue: queue, continuation: c)
                }
            }
        } onCancel: {
            queue.async { delegate.end(cancelled: true) }
        }
    }

    private final class ProbeDelegate: FilmLabUpdateRedirects, URLSessionDataDelegate, @unchecked Sendable {
        // Touched only on the probe's serial queue.
        let want: Int64
        var probes: [FilmLabUpdateProbe] = []
        var tasks: [Int: (index: Int, task: URLSessionDataTask)] = [:]
        var open = Set<Int>()
        var started = ContinuousClock.now
        var continuation: CheckedContinuation<[FilmLabUpdateProbe], Error>?
        var deadline: DispatchSourceTimer?
        var cancelled = false

        init(want: Int64, allowLocalHTTP: Bool) {
            self.want = want
            super.init(allowLocalHTTP: allowLocalHTTP)
        }

        func begin(_ sources: [URL], session: URLSession, limit: TimeInterval, queue: DispatchQueue,
                   continuation: CheckedContinuation<[FilmLabUpdateProbe], Error>) {
            self.continuation = continuation
            // A cancel that arrived before the probes were set up.
            if cancelled { end(cancelled: true); return }
            probes = sources.map { FilmLabUpdateProbe(url: $0) }
            started = .now
            for (index, url) in sources.enumerated() {
                guard allows(url) else { probes[index].failed = true; continue }
                var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: limit)
                request.setValue("bytes=0-\(want - 1)", forHTTPHeaderField: "Range")
                request.setValue("FilmLab/\(FilmLabUpdater.runningVersion)", forHTTPHeaderField: "User-Agent")
                let task = session.dataTask(with: request)
                tasks[task.taskIdentifier] = (index, task)
                open.insert(task.taskIdentifier)
            }
            if open.isEmpty { end(cancelled: false); return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + limit)
            timer.setEventHandler { [weak self] in self?.end(cancelled: false) }
            deadline = timer
            timer.resume()
            tasks.values.forEach { $0.task.resume() }
        }

        func end(cancelled: Bool) {
            if cancelled { self.cancelled = true }
            deadline?.cancel()
            deadline = nil
            tasks.values.forEach { $0.task.cancel() }
            open.removeAll()
            guard let c = continuation else { return }
            continuation = nil
            if cancelled { c.resume(throwing: CancellationError()) } else { c.resume(returning: probes) }
        }

        private func close(_ task: URLSessionTask) {
            task.cancel()
            open.remove(task.taskIdentifier)
            if open.isEmpty { end(cancelled: false) }
        }

        private var now: Double {
            let d = ContinuousClock.now - started
            return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard let i = tasks[dataTask.taskIdentifier]?.index, continuation != nil else { completionHandler(.cancel); return }
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                  let url = http.url, allows(url) else {
                probes[i].failed = true
                completionHandler(.cancel)
                close(dataTask)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard let i = tasks[dataTask.taskIdentifier]?.index, open.contains(dataTask.taskIdentifier) else { return }
            let t = now
            if probes[i].firstByte == nil { probes[i].firstByte = t }
            probes[i].bytes = min(want, probes[i].bytes + Int64(data.count))
            probes[i].lastByte = t
            // A server that ignores Range would send the whole archive: stop at what was asked.
            if probes[i].bytes >= want { probes[i].finished = true; close(dataTask) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let i = tasks[task.taskIdentifier]?.index, open.contains(task.taskIdentifier) else { return }
            if error == nil, probes[i].bytes > 0 { probes[i].finished = true } else { probes[i].failed = true }
            close(task)
        }
    }
}

/// Whether a download slower than its probe should give way: judged over at least `window` seconds, it switches when
/// the time left here is more than twice a whole download from the other source at that source's probed pace.
struct FilmLabUpdateSwitchJudge {
    let length: Int64
    let alternative: Double?
    let window: Double
    private var samples: [(t: Double, bytes: Double)] = [(0, 0)]

    init(length: Int64, alternative: Double?, window: Double) {
        self.length = length
        self.alternative = alternative
        self.window = window
    }

    mutating func shouldSwitch(at t: Double, fraction: Double) -> Bool {
        guard let alternative, length > 0 else { return false }
        // The most that has arrived: a restart on the same source is not negative speed.
        let bytes = max(samples.last?.bytes ?? 0, max(0, min(1, fraction)) * Double(length))
        samples.append((t, bytes))
        // The baseline is the newest sample at least `window` old: a short dip inside the window cannot decide.
        while samples.count > 2, t - samples[1].t >= window { samples.removeFirst() }
        guard let base = samples.first, t - base.t >= window else { return false }
        let remaining = Double(length) - bytes
        guard remaining > 0 else { return false }
        let rate = (bytes - base.bytes) / (t - base.t)
        return rate <= 0 || remaining / rate > 2 * alternative
    }
}

/// The judge as the download's progress callback reaches it, on URLSession's queue; it cancels the transfer once.
final class FilmLabUpdateSwitchWatch: @unchecked Sendable {
    private let lock = NSLock()
    private var judge: FilmLabUpdateSwitchJudge
    private let started = ContinuousClock.now
    private var task: Task<Void, Error>?
    private var didFire = false

    init(length: Int64, alternative: Double?, window: Double) {
        judge = FilmLabUpdateSwitchJudge(length: length, alternative: alternative, window: window)
    }

    var fired: Bool { lock.lock(); defer { lock.unlock() }; return didFire }

    func attach(_ task: Task<Void, Error>) {
        lock.lock()
        self.task = task
        let cancel = didFire
        lock.unlock()
        if cancel { task.cancel() }
    }

    func record(_ fraction: Double) {
        let d = ContinuousClock.now - started
        let t = Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
        lock.lock()
        guard !didFire, judge.shouldSwitch(at: t, fraction: fraction) else { lock.unlock(); return }
        didFire = true
        let task = self.task
        lock.unlock()
        task?.cancel()
    }
}

// MARK: - download, check, stage, swap

enum FilmLabUpdateInstall {
    typealias Failure = FilmLabUpdateFailure
    typealias Staged = FilmLabUpdateStaged

    static func canUpdate(path: String, volumeReadOnly: Bool, parentWritable: Bool, appWritable: Bool) -> Bool {
        !path.contains("/AppTranslocation/") && !volumeReadOnly && parentWritable && appWritable
    }

    /// The Ed25519 keys among `publicKeys`; an entry that is not one is skipped, never trusted.
    static func verifiers(_ publicKeys: [String]) -> [Curve25519.Signing.PublicKey] {
        publicKeys.compactMap { Data(base64Encoded: $0).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) } }
    }

    /// True when any one of `publicKeys` verifies `signature` over `bytes`.
    static func validArchive(_ bytes: Data, signature: String, publicKeys: [String]) -> Bool {
        guard let sig = Data(base64Encoded: signature) else { return false }
        return verifiers(publicKeys).contains { $0.isValidSignature(sig, for: bytes) }
    }

    static var installedApp: URL { Bundle.main.bundleURL.resolvingSymlinksInPath() }

    static func prepare(_ item: FilmLabUpdateItem, progress: @escaping @Sendable (Double) -> Void,
                        verifying: @escaping @Sendable () -> Void,
                        installed: URL = installedApp, runningBuild: String = FilmLabUpdater.runningBuild,
                        runningVersion: String = FilmLabUpdater.runningVersion,
                        publicKeys: [String] = FilmLabUpdateConfig.publicKeys,
                        registry: URL = FilmLabUpdateWork.registry,
                        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
                        feedOverride: URL? = FilmLabUpdateConfig.feedOverride,
                        probe: @escaping @Sendable ([URL]) async throws -> [FilmLabUpdateProbe] = { sources in
                            try await FilmLabUpdateSourceProbe.measure(sources)
                        },
                        switchWindow: Double = 10,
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
        guard !verifiers(publicKeys).isEmpty else {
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
        let bad = L("The downloaded file did not pass the check and was thrown away. FilmLab was not changed.")
        var lastBadFile: Failure?
        var lastDownloadError: Error?
        var accepted = false
        var queue = FilmLabUpdateConfig.archiveSources(item, feedOverride: feedOverride).filter { FilmLabUpdateConfig.allowed($0) }
        // The fastest source first: the Hong Kong mirror helps in mainland China and slows a download in the US.
        // The probe's bytes are counted and thrown away; nothing of them reaches `archive`.
        var probes: [FilmLabUpdateProbe] = []
        if queue.count > 1 {
            probes = try await probe(queue)
            queue = FilmLabUpdateSourceProbe.rank(queue, probes, length: item.length)
            Log.note(.app, "update: sources", ["order": queue.map { $0.host ?? "?" }.joined(separator: " > "),
                                                "probes": probes.map(\.summary).joined(separator: "; ")])
        }
        try Task.checkCancellation()
        var switched = false
        while !queue.isEmpty {
            let source = queue.removeFirst()
            try Task.checkCancellation()
            // A source slower than its probe yields once to the fastest other probed source; never back again.
            let alternative = switched ? nil : queue.lazy.compactMap { url in
                probes.first { $0.url == url }?.estimate(item.length).map { (url: url, seconds: $0) }
            }.first
            let watch = FilmLabUpdateSwitchWatch(length: item.length, alternative: alternative?.seconds, window: switchWindow)
            do {
                let child = Task {
                    try await transfer(source, archive) { fraction in
                        progress(fraction)
                        watch.record(fraction)
                    }
                }
                watch.attach(child)
                try await withTaskCancellationHandler { try await child.value } onCancel: { child.cancel() }
            } catch {
                if watch.fired, !Task.isCancelled, let alternative {
                    // The partial file is from the slow source: start the other one afresh, keep this one as a fallback.
                    Log.note(.app, "update: switching source", ["from": source.host ?? "?", "to": alternative.url.host ?? "?"])
                    switched = true
                    if fm.fileExists(atPath: archive.path) { try fm.removeItem(at: archive) }
                    queue.removeAll { $0 == alternative.url }
                    queue = [alternative.url] + queue + [source]
                    continue
                }
                try FilmLabUpdateConfig.checkCancellation(error)
                lastDownloadError = error
                if fm.fileExists(atPath: archive.path) { try fm.removeItem(at: archive) }
                continue
            }
            try Task.checkCancellation()
            let size = (try? fm.attributesOfItem(atPath: archive.path)[.size] as? NSNumber)?.int64Value ?? -1
            if item.length <= 0 || size != item.length {
                lastBadFile = fail(bad, "length \(size) != \(item.length)")
            } else if let bytes = try? Data(contentsOf: archive, options: .mappedIfSafe),
                      validArchive(bytes, signature: item.signature, publicKeys: publicKeys) {
                accepted = true
                break
            } else {
                lastBadFile = fail(bad, "EdDSA signature does not match")
            }
            if fm.fileExists(atPath: archive.path) { try fm.removeItem(at: archive) }
        }
        try Task.checkCancellation()
        guard accepted else {
            if let lastBadFile { throw lastBadFile }
            throw fail(L("The update could not be downloaded. FilmLab was not changed."),
                       "download: \(lastDownloadError ?? URLError(.unsupportedURL))")
        }
        verifying()

        try Task.checkCancellation()
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        try? fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
        guard run("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path]).status == 0 else {
            throw fail(bad, "ditto could not unpack")
        }
        try Task.checkCancellation()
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
        var failure: Error?
        var responseMonitor: DispatchSourceTimer?
        init(progress: @escaping @Sendable (Double) -> Void, target: URL, allowLocalHTTP: Bool) {
            self.progress = progress
            self.target = target
            super.init(allowLocalHTTP: allowLocalHTTP)
        }

        private func usable(_ response: URLResponse?) -> Bool {
            guard let http = response as? HTTPURLResponse, let url = http.url else { return false }
            return (200..<300).contains(http.statusCode) && allows(url)
        }

        func watchHeaders(of task: URLSessionDownloadTask, on queue: DispatchQueue) {
            // Download tasks have no response delegate callback. Check for headers on the delegate
            // queue so an HTTP error can fail over even if its body never arrives.
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(100))
            timer.setEventHandler { [weak self, weak task] in
                guard let self, let task, let response = task.response as? HTTPURLResponse,
                      !(300..<400).contains(response.statusCode) else { return }
                self.responseMonitor?.cancel()
                self.responseMonitor = nil
                if !self.usable(response) {
                    self.failure = URLError(.badServerResponse)
                    task.cancel()
                }
            }
            responseMonitor = timer
            timer.resume()
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didResumeAtOffset offset: Int64,
                        expectedTotalBytes expected: Int64) {
            if expected > 0 { progress(Double(offset) / Double(expected)) }
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                        totalBytesWritten written: Int64, totalBytesExpectedToWrite expected: Int64) {
            if let response = downloadTask.response, !usable(response) {
                failure = URLError(.badServerResponse)
                downloadTask.cancel()
                return
            }
            if expected > 0 { progress(Double(written) / Double(expected)) }
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            guard usable(downloadTask.response) else {
                failure = URLError(.badServerResponse)
                return
            }
            do { try FileManager.default.moveItem(at: location, to: target) } catch { failure = error }
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            responseMonitor?.cancel()
            responseMonitor = nil
            let c = continuation; continuation = nil
            if let response = task.response, !usable(response) { failure = URLError(.badServerResponse) }
            if let e = failure ?? error { c?.resume(throwing: e) } else { c?.resume() }
        }
    }

    static func download(_ url: URL, to target: URL, progress: @escaping @Sendable (Double) -> Void,
                         configuration: URLSessionConfiguration = .ephemeral, idleTimeout: TimeInterval = 20,
                         retryPause: Duration = .milliseconds(400),
                         allowLocalHTTP: Bool = FilmLabUpdateConfig.isCheckCopy && FilmLabUpdateConfig.forcedLaunchCheck)
        async throws {
        guard FilmLabUpdateConfig.allowed(url, isCheck: allowLocalHTTP, argPresent: allowLocalHTTP)
        else { throw URLError(.unsupportedURL) }
        let config = configuration.copy() as! URLSessionConfiguration
        config.timeoutIntervalForRequest = idleTimeout
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: idleTimeout)
        request.setValue("FilmLab/\(FilmLabUpdater.runningVersion)", forHTTPHeaderField: "User-Agent")
        let delegate = DownloadDelegate(progress: progress, target: target, allowLocalHTTP: allowLocalHTTP)
        let networkQueue = DispatchQueue(label: "FilmLab.update.download")
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = networkQueue
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: delegateQueue)
        // Keep the ephemeral session alive while its resume data can still refer to a partial file.
        defer { session.finishTasksAndInvalidate() }
        var resumeData: Data?
        var stalled = false
        for retry in 0...3 {
            try Task.checkCancellation()
            do {
                try await downloadAttempt(request, resumeData: resumeData, session: session,
                                          delegate: delegate, queue: networkQueue)
                try Task.checkCancellation()
                return
            } catch {
                try FilmLabUpdateConfig.checkCancellation(error)
                let code = (error as? URLError)?.code
                resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
                // A stall keeps what has arrived and continues here once; a second one, or a source that
                // sent nothing, yields to the next URL.
                let continuesStall = code == .timedOut && resumeData != nil && !stalled
                if code == .timedOut { stalled = true }
                guard retry < 3, continuesStall ||
                      [.networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed]
                          .contains(code) else { throw error }
                try await Task.sleep(for: retryPause)
            }
        }
    }

    private static func downloadAttempt(_ request: URLRequest, resumeData: Data?, session: URLSession,
                                        delegate: DownloadDelegate, queue: DispatchQueue) async throws {
        let cancellation = DownloadCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                queue.async {
                    delegate.continuation = c
                    delegate.failure = nil
                    let task = resumeData.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: request)
                    delegate.watchHeaders(of: task, on: queue)
                    cancellation.start(task)
                }
            }
        } onCancel: { cancellation.cancel() }
    }

    /// Cancellation can arrive before the continuation installs its URLSession task.
    private final class DownloadCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var task: URLSessionDownloadTask?
        private var cancelled = false
        func start(_ task: URLSessionDownloadTask) {
            lock.lock()
            self.task = task
            task.resume()
            if cancelled { task.cancel() }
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
