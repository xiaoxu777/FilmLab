// filmlab_update_selftest.swift — the updater's trust boundary and actual swap helper, without launching FilmLab.
import Foundation
import CryptoKit
import Darwin

#if FILMLAB_UPDATE_SELFTEST
func L(_ text: String) -> String { text }
enum Log {
    enum Category { case app }
    static let messages = Locked<[String]>([])
    static func note(_ category: Category, _ message: String, _ fields: [String: String] = [:]) {
        messages.mutate { $0.append(message) }
    }
    static func warn(_ category: Category, _ message: String, _ fields: [String: String] = [:]) {}
    static func words(_ error: Error) -> String { String(describing: error) }
}
#endif

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value
    init(_ value: Value) { storage = value }
    func mutate<T>(_ body: (inout Value) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body(&storage)
    }
    var value: Value { self.mutate { $0 } }
}

/// Holds a real URLSession download open until the Swift task cancels it; no server or network is needed.
final class HeldDownload: URLProtocol, @unchecked Sendable {
    static let started = Locked(false)
    static let stopped = Locked(false)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.started.mutate { $0 = true }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Length": "1000000"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("partial".utf8))
    }
    override func stopLoading() { Self.stopped.mutate { $0 = true } }
}

final class TestBackend: FilmLabUpdateBackend, @unchecked Sendable {
    let root: URL
    let item: FilmLabUpdateItem
    let calls = Locked<[String]>([])
    var installFails = true
    @MainActor var sheetVisible: (() -> Bool)?
    let sawSheetAtInstall = Locked(false)
    var locationFails = false
    var holdDownload = false
    let callbacks = Locked<[@Sendable () -> Void]>([])
    init(root: URL, item: FilmLabUpdateItem) { self.root = root; self.item = item }
    func fetch() async throws -> [FilmLabUpdateItem] { calls.mutate { $0.append("fetch") }; return [item] }
    func prepare(_ item: FilmLabUpdateItem, progress: @escaping @Sendable (Double) -> Void,
                 verifying: @escaping @Sendable () -> Void) async throws -> FilmLabUpdateStaged {
        calls.mutate { $0.append("prepare") }
        if locationFails {
            throw FilmLabUpdateFailure(message: "location", detail: "test", cannotUpdateInPlace: true)
        }
        callbacks.mutate { $0.append(verifying) }
        progress(0.5)
        if holdDownload { try await Task.sleep(nanoseconds: 5_000_000_000) }
        return .init(work: root, app: root, installed: root, executable: "fake")
    }
    @MainActor func install(_ staged: FilmLabUpdateStaged, willQuit: @MainActor @Sendable () -> Void) async throws {
        calls.mutate { $0.append("install") }
        sawSheetAtInstall.mutate { $0 = sheetVisible?() == true }
        if installFails { throw FilmLabUpdateFailure(message: "install failed", detail: "test") }
        willQuit()
    }
    func discard(_ staged: FilmLabUpdateStaged) { calls.mutate { $0.append("discard") } }
}

@main
struct FilmLabUpdateSelfTest {
    @MainActor static func main() async throws {
        var passed = 0, failed = 0
        func expect(_ ok: Bool, _ what: String) {
            if ok { passed += 1 } else { failed += 1; print("  FAIL  \(what)") }
        }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("FilmLab-update-selftest-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        func item(_ build: String = "2", _ version: String = "2.10") -> FilmLabUpdateItem {
            .init(version: version, build: build, url: URL(string: "https://example.invalid/update.zip")!,
                  length: 0, signature: "", minimumSystem: nil, notes: [])
        }
        func waitFor(_ condition: () -> Bool) async {
            for _ in 0..<300 {
                if condition() { return }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
        }

        // The same rule must protect choosing an offer and a caller going straight to prepare().
        for (candidate, newer, name) in [(item("1", "2.9"), false, "same"),
                                          (item("0", "9"), false, "older build"),
                                          (item("2", "1"), true, "newer build"),
                                          (item("1", "2.10"), true, "numeric short version"),
                                          (item("1", "2.8"), false, "older short version")] {
            expect(FilmLabAppcast.isNewer(candidate, thanBuild: "1", version: "2.9") == newer, name)
            expect((FilmLabAppcast.newest([candidate], thanBuild: "1", version: "2.9", system: "27") != nil) == newer,
                   "offer selection: " + name)
            if !newer {
                do {
                    _ = try await FilmLabUpdateInstall.prepare(candidate, progress: { _ in }, verifying: {},
                                                               installed: root, runningBuild: "1", runningVersion: "2.9")
                    expect(false, "prepare refuses " + name)
                } catch {
                    expect((error as? FilmLabUpdateFailure)?.detail == "release is not newer", "prepare refuses " + name)
                }
            }
        }
        expect(FilmLabAppcast.compare("2.10", "2.9") > 0, "2.10 exceeds 2.9")
        expect(FilmLabAppcast.compare("2.9.0", "2.9") == 0, "missing numeric part is zero")
        for (output, team) in [("Executable=/a\nTeamIdentifier=Z279W68W6M\nRuntime Version=1", "Z279W68W6M"),
                               ("Signature=adhoc\nTeamIdentifier=not set\n", nil),
                               ("Executable=/a\nSignature=adhoc", nil), ("TeamIdentifier=\n", nil)] {
            expect(FilmLabUpdateInstall.parseTeamIdentifier(output) == team, "pure Team ID parsing: \(team ?? "none")")
        }
        for (running, candidate, matches) in [("A", "A", true), ("A", "B", false), ("A", nil, false), (nil, "B", true)] {
            expect(FilmLabUpdateInstall.teamMatches(running: running, candidate: candidate) == matches, "team equality policy")
        }
        for isCheck in [false, true] {
            for arg in [false, true] {
                for host in ["127.0.0.1", "localhost", "example.com", "localhost.evil", "[::1]"] {
                    let allowed = FilmLabUpdateConfig.allowed(URL(string: "http://\(host)/a")!, isCheck: isCheck, argPresent: arg)
                    expect(allowed == (isCheck && arg && ["127.0.0.1", "localhost"].contains(host)), "HTTP \(host) \(isCheck) \(arg)")
                }
                expect(FilmLabUpdateConfig.allowed(URL(string: "https://example.com/a")!, isCheck: isCheck, argPresent: arg), "HTTPS allowed")
                expect(!FilmLabUpdateConfig.allowed(URL(string: "file:///tmp/a")!, isCheck: isCheck, argPresent: arg), "file URL refused")
            }
        }
        expect(!FilmLabUpdateConfig.allowed(URL(string: "https:/missing-host")!, isCheck: true, argPresent: true), "missing host refused")
        for (path, readOnly, parentWritable, appWritable, result) in [
            ("/Applications/FilmLab.app", false, true, true, true),
            ("/Volumes/FilmLab/FilmLab.app", true, true, true, false),
            ("/private/var/AppTranslocation/abc/FilmLab.app", false, true, true, false),
            ("/Applications/FilmLab.app", false, false, true, false),
            ("/Applications/FilmLab.app", false, true, false, false)] {
            expect(FilmLabUpdateInstall.canUpdate(path: path, volumeReadOnly: readOnly,
                                                  parentWritable: parentWritable, appWritable: appWritable) == result,
                   "update location \(path) \(readOnly) \(parentWritable) \(appWritable)")
        }

        // An actual zip gives the byte signature test the same input as production's pre-unpack gate.
        let payload = root.appendingPathComponent("payload.app")
        try fm.createDirectory(at: payload.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.filmlab.test.payload", "CFBundleVersion": "2",
                                   "CFBundleShortVersionString": "2.10", "CFBundleExecutable": "test-executable",
                                   "CFBundlePackageType": "APPL"]
        try (info as NSDictionary).write(to: payload.appendingPathComponent("Contents/Info.plist"))
        try fm.copyItem(atPath: "/bin/sleep", toPath: payload.appendingPathComponent("Contents/MacOS/test-executable").path)
        expect(FilmLabUpdateInstall.run("/usr/bin/codesign", ["--force", "--sign", "-", payload.path]).status == 0,
               "sign fake bundle ad-hoc")
        let archive = root.appendingPathComponent("signed.zip")
        expect(FilmLabUpdateInstall.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", payload.path, archive.path]).status == 0,
               "make real test archive")
        let bytes = try Data(contentsOf: archive)
        let key = Curve25519.Signing.PrivateKey()
        let signature = try key.signature(for: bytes).base64EncodedString()
        let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        expect(FilmLabUpdateInstall.validArchive(bytes, signature: signature, publicKey: publicKey), "valid archive signature")
        expect(!FilmLabUpdateInstall.validArchive(bytes + Data([0]), signature: signature, publicKey: publicKey), "tampered archive refused")
        expect(!FilmLabUpdateInstall.validArchive(bytes, signature: signature,
                 publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()), "wrong archive key refused")
        expect(!FilmLabUpdateInstall.validArchive(bytes, signature: "bad", publicKey: publicKey), "malformed signature refused")
        let registry = root.appendingPathComponent("ledger")
        let installed = root.appendingPathComponent("installed.app")
        try fm.createDirectory(at: installed, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: installed.appendingPathComponent("unchanged"))
        var release = item(); release.signature = signature; release.length = Int64(bytes.count)
        func prepare(_ release: FilmLabUpdateItem, data: Data) async throws -> FilmLabUpdateStaged {
            try await FilmLabUpdateInstall.prepare(release, progress: { _ in }, verifying: {}, installed: installed,
                runningBuild: "1", runningVersion: "2.9", publicKey: publicKey, registry: registry,
                bundleIdentifier: "com.filmlab.test.payload", transfer: { _, target, _ in try data.write(to: target) })
        }
        let staged = try await prepare(release, data: bytes)
        expect(fm.fileExists(atPath: staged.app.path), "valid signed archive stages")
        let workVolume = try fm.attributesOfFileSystem(forPath: staged.work.path)[.systemNumber] as? NSNumber
        let appVolume = try fm.attributesOfFileSystem(forPath: installed.path)[.systemNumber] as? NSNumber
        expect(workVolume != nil && workVolume == appVolume, "staging stays on installed app's volume")
        expect(Log.messages.value.contains("update: running build is ad-hoc; team check skipped"), "ad-hoc team skip logged")
        FilmLabUpdateWork.remove(staged.work, registry: registry)
        let failedWork = Locked<URL?>(nil)
        var changed = bytes; changed[0] ^= 1
        let tampered = changed
        do {
            _ = try await FilmLabUpdateInstall.prepare(release, progress: { _ in }, verifying: {}, installed: installed,
                runningBuild: "1", runningVersion: "2.9", publicKey: publicKey, registry: registry,
                transfer: { _, target, _ in failedWork.mutate { $0 = target.deletingLastPathComponent() }; try tampered.write(to: target) })
            expect(false, "tampered prepare refuses")
        } catch {
            expect((error as? FilmLabUpdateFailure)?.detail == "EdDSA signature does not match", "signature refuses before unpack")
        }
        expect(failedWork.value.map { !fm.fileExists(atPath: $0.path) } == true, "failed prepare removes work")
        var short = release; short.length += 1
        do { _ = try await prepare(short, data: bytes); expect(false, "length mismatch refused") }
        catch { expect((error as? FilmLabUpdateFailure)?.detail.hasPrefix("length ") == true, "length mismatch refused") }
        // A signed archive with a modified executable must still fail the independent codesign gate.
        try Data("broken executable".utf8).write(to: payload.appendingPathComponent("Contents/MacOS/test-executable"))
        let brokenZip = root.appendingPathComponent("broken.zip")
        _ = FilmLabUpdateInstall.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", payload.path, brokenZip.path])
        let brokenBytes = try Data(contentsOf: brokenZip)
        var brokenRelease = release
        brokenRelease.length = Int64(brokenBytes.count)
        brokenRelease.signature = try key.signature(for: brokenBytes).base64EncodedString()
        do { _ = try await prepare(brokenRelease, data: brokenBytes); expect(false, "codesign rejects broken app") }
        catch { expect((error as? FilmLabUpdateFailure)?.detail == "codesign --verify failed", "codesign rejects broken app") }

        // Cancelling the Swift attempt must reach URLSession and unwind the owning work directory.
        let cancelWork = Locked<URL?>(nil)
        let cancelledRelease = release
        let cancel = Task {
            try await FilmLabUpdateInstall.prepare(cancelledRelease, progress: { _ in }, verifying: {}, installed: installed,
                runningBuild: "1", runningVersion: "2.9", publicKey: publicKey, registry: registry,
                transfer: { url, target, progress in
                    cancelWork.mutate { $0 = target.deletingLastPathComponent() }
                    let configuration = URLSessionConfiguration.ephemeral
                    configuration.protocolClasses = [HeldDownload.self]
                    try await FilmLabUpdateInstall.download(url, to: target, progress: progress, configuration: configuration)
                })
        }
        await waitFor { HeldDownload.started.value }
        expect(HeldDownload.started.value, "URLSession download started")
        cancel.cancel()
        do { _ = try await cancel.value; expect(false, "download cancellation throws") }
        catch { expect(true, "download cancellation throws") }
        await waitFor { HeldDownload.stopped.value }
        expect(HeldDownload.stopped.value, "cancel reached URLSession task")
        expect(cancelWork.value.map { !fm.fileExists(atPath: $0.path) } == true, "cancel removed work directory")
        let retry = try await prepare(release, data: bytes)
        expect(retry.work != cancelWork.value && retry.work != failedWork.value, "retry uses fresh work directory")
        FilmLabUpdateWork.remove(retry.work, registry: registry)
        expect((try Data(contentsOf: installed.appendingPathComponent("unchanged"))) == Data("original".utf8), "installed app untouched")
        expect((try fm.contentsOfDirectory(atPath: installed.path)) == ["unchanged"], "installed app folder untouched")
        expect((try fm.contentsOfDirectory(atPath: registry.path)).isEmpty, "failed and cancelled attempt ledgers removed")

        let leftover = try FilmLabUpdateWork.create(near: installed, registry: registry)
        FilmLabUpdateWork.removeLeftovers(registry: registry)
        expect(fm.fileExists(atPath: leftover.path), "live attempt never swept")
        var mark = try JSONSerialization.jsonObject(with: Data(contentsOf: leftover.appendingPathComponent(FilmLabUpdateWork.marker))) as! [String: Any]
        mark["pid"] = Int32.max
        let deadData = try JSONSerialization.data(withJSONObject: mark)
        try deadData.write(to: leftover.appendingPathComponent(FilmLabUpdateWork.marker))
        try deadData.write(to: FilmLabUpdateWork.record(for: leftover, registry: registry))
        try String(getpid()).write(to: leftover.appendingPathComponent(".filmlab-helper-pid"), atomically: true, encoding: .utf8)
        FilmLabUpdateWork.removeLeftovers(registry: registry)
        expect(fm.fileExists(atPath: leftover.path), "live helper never swept during new app launch")
        try fm.removeItem(at: leftover.appendingPathComponent(".filmlab-helper-pid"))
        FilmLabUpdateWork.removeLeftovers(registry: registry)
        expect(!fm.fileExists(atPath: leftover.path), "marked dead attempt swept on next launch")
        let unmarked = try FilmLabUpdateWork.create(near: installed, registry: registry)
        try fm.removeItem(at: unmarked.appendingPathComponent(FilmLabUpdateWork.marker))
        mark["path"] = unmarked.path
        try JSONSerialization.data(withJSONObject: mark).write(to: FilmLabUpdateWork.record(for: unmarked, registry: registry))
        FilmLabUpdateWork.removeLeftovers(registry: registry)
        expect(fm.fileExists(atPath: unmarked.path), "unmarked folder never swept")
        FilmLabUpdateWork.remove(unmarked, registry: registry)

        // Gift data uses injectable bundle and storage; no user's Application Support or defaults are read.
        let gift = root.appendingPathComponent("gift.bundle")
        try fm.createDirectory(at: gift.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        let greeting: [String: String] = ["CFBundleIdentifier": "com.filmlab.test.gift", "FilmLabGreetingName": "Vanessa",
                                        "FilmLabGreetingStyle": "quiet", "FilmLabGreetingFontFile": "greeting.otf",
                                        "FilmLabGreetingFontName": "TestFont"]
        try (greeting as NSDictionary).write(to: gift.appendingPathComponent("Contents/Info.plist"))
        let font = Data("test font bytes".utf8)
        try font.write(to: gift.appendingPathComponent("Contents/Resources/greeting.otf"))
        let kept = root.appendingPathComponent("KeptGreeting")
        FilmLabUpdateInstall.keepGreeting(bundle: Bundle(url: gift)!, folder: kept)
        let plain = root.appendingPathComponent("plain.bundle")
        try fm.createDirectory(at: plain.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        try (["CFBundleIdentifier": "com.filmlab.test.plain"] as NSDictionary).write(to: plain.appendingPathComponent("Contents/Info.plist"))
        let ordinaryBundle = Bundle(url: plain)!
        for k in ["FilmLabGreetingName", "FilmLabGreetingStyle", "FilmLabGreetingFontFile", "FilmLabGreetingFontName"] {
            expect(FilmLabKeptGreeting.value(k, bundle: ordinaryBundle, folder: kept) == greeting[k], "kept greeting round trip: " + k)
        }
        expect(FilmLabKeptGreeting.value("FilmLabGreetingName", bundle: Bundle(url: gift)!, folder: kept) == "Vanessa", "bundle greeting wins")
        expect(try Data(contentsOf: FilmLabKeptGreeting.fontURL("greeting.otf", bundle: ordinaryBundle, folder: kept)!) == font,
               "kept font round trip")

        // Execute the production script, including a missing staged bundle and a process that exits at once.
        let helper = root.appendingPathComponent("install.zsh")
        try FilmLabUpdateInstall.helperScript.write(to: helper, atomically: true, encoding: .utf8)
        expect(FilmLabUpdateInstall.run("/bin/zsh", ["-n", helper.path]).status == 0, "helper syntax")
        for scenario in ["success", "missing", "exits", "mv-first", "mv-aside", "mv-restore"] {
            let sandbox = root.appendingPathComponent("helper-" + scenario)
            let dest = sandbox.appendingPathComponent("Different Name.app")
            let work = sandbox.appendingPathComponent("work")
            let new = work.appendingPathComponent("New.app")
            let pids = sandbox.appendingPathComponent("started")
            let record = sandbox.appendingPathComponent("record")
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            try Data().write(to: record)
            func fakeApp(_ app: URL, label: String, exits: Bool) throws {
                try fm.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
                try Data(label.utf8).write(to: app.appendingPathComponent("identity"))
                let executable = app.appendingPathComponent("Contents/MacOS/test-executable")
                let fixture = "#!/bin/zsh\nprint -r -- \"$$ \(label)\" >> \"$1\"\n"
                    + "oldBundles=(\"${0:h:h:h:h}\"/.*-old-*.app(N))\n"
                    + "(( ${#oldBundles} )) && print -r -- kept-old >> \"$1\"\n"
                    + "\(exits ? "exit 0" : "exec /bin/sleep 30")\n"
                try fixture.write(to: executable, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            }
            try fakeApp(dest, label: "old", exits: false)
            if scenario != "missing" { try fakeApp(new, label: "new", exits: scenario == "exits" || scenario == "mv-restore" || scenario == "mv-aside") }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = [helper.path, String(Int32.max), work.path, new.path, dest.path,
                                 sandbox.appendingPathComponent("log").path, "exec", "test-executable", record.path, pids.path]
            var env = ProcessInfo.processInfo.environment
            env["FILMLAB_UPDATE_EXEC_WAIT"] = "0.2"
            env["FILMLAB_UPDATE_QUIT_TICKS"] = "1"
            env["FILMLAB_UPDATE_OPEN_TICKS"] = "1"
            if scenario.hasPrefix("mv-") {
                let bin = sandbox.appendingPathComponent("bin")
                try fm.createDirectory(at: bin, withIntermediateDirectories: true)
                let wrapper = bin.appendingPathComponent("mv")
                let failAt = scenario == "mv-first" ? 1 : (scenario == "mv-aside" ? 3 : 4)
                let script = "#!/bin/zsh\nn=0; [[ -f $FILMLAB_TEST_COUNT ]] && n=$(cat \"$FILMLAB_TEST_COUNT\"); ((n++)); print $n > \"$FILMLAB_TEST_COUNT\"\n(( n == \(failAt) )) && exit 1\nexec /bin/mv \"$@\"\n"
                try script.write(to: wrapper, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)
                env["PATH"] = bin.path + ":/usr/bin:/bin:/usr/sbin:/sbin"
                env["FILMLAB_TEST_COUNT"] = sandbox.appendingPathComponent("count").path
            }
            process.environment = env
            try process.run(); process.waitUntilExit()
            await waitFor { ((try? String(contentsOf: pids, encoding: .utf8)) ?? "").contains(scenario == "success" ? " new" : " old") }
            let launches = (try? String(contentsOf: pids, encoding: .utf8)) ?? ""
            let identity = (try? String(contentsOf: dest.appendingPathComponent("identity"), encoding: .utf8)) ?? "missing"
            expect(process.terminationStatus == (scenario == "success" ? 0 : 1), "helper exit: " + scenario)
            if scenario == "success" { expect(launches.contains("kept-old"), "old app retained until new executable starts") }
            let helperLog = try String(contentsOf: sandbox.appendingPathComponent("log"), encoding: .utf8)
            if scenario == "missing" || scenario == "exits" || scenario == "mv-restore" || scenario == "mv-aside" {
                expect(helperLog.contains("rolled back; reopening old app"), "rollback logged: " + scenario)
            }
            expect(identity == (scenario == "success" ? "new" : "old"), "helper working destination: " + scenario)
            expect(launches.contains(scenario == "success" ? " new" : " old"), "helper reopens expected app: " + scenario)
            expect(!fm.fileExists(atPath: work.path) && !fm.fileExists(atPath: record.path), "helper cleanup: " + scenario)
            let remaining = try fm.contentsOfDirectory(atPath: sandbox.path)
            expect(!remaining.contains(where: { $0.contains("-old-") || $0.contains("-failed-") }), "helper leaves no old/failed copies: " + scenario)
            for line in launches.split(separator: "\n") {
                if let pid = Int32(line.split(separator: " ")[0]) { kill(pid, SIGTERM) }
            }
        }

        // The observable model only needs this protocol fake to exercise failure and download-page states.
        let backend = TestBackend(root: root, item: item("999999999999", "99"))
        let suite = "filmlab-update-selftest-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("keep", forKey: "user.setting")
        let model = FilmLabUpdater(backend: backend, defaults: defaults)
        backend.sheetVisible = { [weak model] in model?.shownItem != nil }
        model.check()
        await waitFor { !model.isBusy }
        expect(backend.calls.value == ["fetch"] && model.offer == backend.item, "UI fetches through backend protocol")
        expect(defaults.string(forKey: "user.setting") == "keep" && defaults.object(forKey: "filmlab.update.lastCheck") is Date,
               "check only writes timestamp in injected defaults")
        model.install(backend.item)
        await waitFor { !model.isBusy }
        expect(backend.calls.value == ["fetch", "prepare", "install"], "UI installs through backend protocol")
        expect(backend.sawSheetAtInstall.value, "sheet stays up until helper starts")
        expect(model.phase == .failed("install failed") && model.shownItem == backend.item, "install failure keeps sheet's item and error")
        backend.locationFails = true
        model.install(backend.item)
        await waitFor { !model.isBusy }
        expect(model.downloadPage == FilmLabUpdateConfig.downloadPage && model.shownItem == backend.item, "cannot-update state carries download page and sheet")
        backend.locationFails = false
        backend.holdDownload = true
        model.install(backend.item)
        await waitFor { backend.calls.value.filter { $0 == "prepare" }.count == 3 }
        model.cancelDownload()
        await waitFor { !model.isBusy }
        expect(model.phase == .available(backend.item), "UI cancel waits for cleanup then offers retry")
        let phase = model.phase
        for callback in backend.callbacks.value { callback() }
        try? await Task.sleep(nanoseconds: 20_000_000)
        expect(model.phase == phase, "late callbacks cannot change the finished attempt")

        // This is deliberately a source assertion: defaults are forbidden to this component except the check timestamp.
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Mac/Update")
        let sources = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        let text = try sources.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        let writes = text.components(separatedBy: "\n").filter { ($0.contains("UserDefaults.") || $0.contains("defaults.")) && ($0.contains(".set(") || $0.contains(".remove") || $0.contains(".register(") || $0.contains(".setPersistentDomain(") || $0.contains(".setVolatileDomain(")) }
        expect(writes.count == 1 && writes[0].contains("set(Date(), forKey: Self.lastCheckKey)"), "only defaults write is lastCheck")
        expect(text.contains("private static let lastCheckKey = \"filmlab.update.lastCheck\""), "lastCheck key unchanged")
        print("filmlab update checks: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
