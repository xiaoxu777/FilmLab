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

final class StubUpdateRequest: URLProtocol, @unchecked Sendable {
    enum Reply { case response(Int, Data), failed(URLError.Code), interrupted, hold }
    static let replies = Locked<[URL: [Reply]]>([:])
    static let requests = Locked<[URL]>([])
    static let stopped = Locked<[URL]>([])

    static func reset(_ replies: [URL: [Reply]]) {
        self.replies.mutate { $0 = replies }
        requests.mutate { $0 = [] }
        stopped.mutate { $0 = [] }
    }

    static var configuration: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Self.self]
        return configuration
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        Self.requests.mutate { $0.append(url) }
        let reply = Self.replies.mutate { $0[url]?.isEmpty == false ? $0[url]!.removeFirst() : nil }
        switch reply {
        case .response(let status, let data):
            let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Length": String(data.count)])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            if !data.isEmpty { client?.urlProtocol(self, didLoad: data) }
            client?.urlProtocolDidFinishLoading(self)
        case .hold: break
        case .failed(let code): client?.urlProtocol(self, didFailWithError: URLError(code))
        default: client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        }
    }
    override func stopLoading() { Self.stopped.mutate { $0.append(request.url!) } }
}

// URLProtocol can exercise failures but cannot produce CFNetwork's native resume data.
// A real loopback response supplies the length, ETag and Range support needed for resuming.
private let resumeServer = #"""
import errno, http.server, socket, sys, time
from pathlib import Path

payload = Path(sys.argv[1]).read_bytes()
requests = Path(sys.argv[2])

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def do_GET(self):
        header = self.headers.get("Range")
        previous = requests.exists()
        with requests.open("a") as log:
            log.write(f"{self.path} {header or '-'}\n")
        offset = int(header.removeprefix("bytes=").split("-")[0]) if header else 0
        self.send_response(206 if header else 200)
        self.send_header("ETag", '"filmlab-selftest"')
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(len(payload) - offset))
        if header:
            self.send_header("Content-Range", f"bytes {offset}-{len(payload)-1}/{len(payload)}")
        self.end_headers()
        if self.path == "/stall.zip" or (self.path == "/stall-once.zip" and not header):
            self.wfile.write(payload[offset:offset + 393216])
            self.wfile.flush()
            time.sleep(10)
        elif not previous and not header:
            self.wfile.write(payload[:393216])
            self.wfile.flush()
            self.connection.shutdown(socket.SHUT_RDWR)
            self.close_connection = True
        else:
            self.wfile.write(payload[offset:])

try:
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
except OSError as error:
    if error.errno not in (errno.EPERM, errno.EACCES):
        raise
    print(f"blocked: {error}")
    sys.exit(0)
print(server.server_port)
server.serve_forever()
"""#

// Sources of different speeds on loopback, for choosing where to download from. /fast serves at once, /slow drips
// 1 KB every 50 ms, /crawl answers a probe at once and then drips a download at 5 KB/s, /norange ignores Range and
// sends 32 MB, /hold never answers. Every request is logged as "<path> <Range or ->".
private let speedServer = #"""
import errno, http.server, socket, sys, time
from pathlib import Path

payload = Path(sys.argv[1]).read_bytes()
log = Path(sys.argv[2])
def note(line):
    with log.open("a") as f:
        f.write(line + "\n")

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *args):
        pass
    def drip(self, body, size, pause):
        for i in range(0, len(body), size):
            self.wfile.write(body[i:i + size]); self.wfile.flush(); time.sleep(pause)
    def do_GET(self):
        kind = self.path.strip("/").split("/")[0]
        header = self.headers.get("Range")
        note(f"{self.path} {header or '-'}")
        if kind == "hold":
            time.sleep(10)
            return
        if kind == "norange":
            body = bytes(32 << 20)
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            sent = 0
            try:
                for i in range(0, len(body), 65536):
                    self.wfile.write(body[i:i + 65536]); sent += 65536; time.sleep(0.002)
                note(f"norange sent {sent} complete")
            except OSError:
                note(f"norange sent {sent} cut")
            return
        start, end = 0, len(payload) - 1
        if header:
            first, last = header.removeprefix("bytes=").split("-")
            start = int(first)
            end = min(int(last), end) if last else end
        body = payload[start:end + 1]
        self.send_response(206 if header else 200)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("ETag", '"filmlab-speed"')
        self.send_header("Content-Length", str(len(body)))
        if header:
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(payload)}")
        self.end_headers()
        probe = header is not None and not header.endswith("-")
        try:
            if kind == "slow":
                self.drip(body, 1024, 0.05)
            elif kind == "crawl" and not probe:
                self.wfile.write(body[:4096]); self.wfile.flush()
                self.drip(body[4096:], 512, 0.1)
            else:
                self.wfile.write(body)
        except OSError:
            pass

try:
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
except OSError as error:
    if error.errno not in (errno.EPERM, errno.EACCES):
        raise
    print(f"blocked: {error}")
    sys.exit(0)
dead = socket.socket()
dead.bind(("127.0.0.1", 0))
dead_port = dead.getsockname()[1]
dead.close()
print(server.server_port, dead_port)
server.serve_forever()
"""#

final class TestBackend: FilmLabUpdateBackend, @unchecked Sendable {
    let root: URL
    let item: FilmLabUpdateItem
    let calls = Locked<[String]>([])
    var installFails = true
    @MainActor var sheetVisible: (() -> Bool)?
    let sawSheetAtInstall = Locked(false)
    var locationFails = false
    var holdDownload = false
    var fetchFails = false
    let callbacks = Locked<[@Sendable () -> Void]>([])
    init(root: URL, item: FilmLabUpdateItem) { self.root = root; self.item = item }
    func fetch() async throws -> [FilmLabUpdateItem] {
        calls.mutate { $0.append("fetch") }
        if fetchFails { throw FilmLabUpdateFailure(message: "offline", detail: "test") }
        return [item]
    }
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
        // Direct prepare() calls keep the given source order and never probe the network.
        let noProbe: @Sendable ([URL]) async throws -> [FilmLabUpdateProbe] = { _ in [] }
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
        // Download page (2026-12-20): FilmLab's page on laminate.one. A failed install and an informational item (no
        // archive, only a page) both lead to a page, and only the owner's own pages may be opened.
        expect(FilmLabUpdateConfig.downloadPage.absoluteString == "https://laminate.one/filmlab/update",
               "download page is laminate.one's FilmLab update page")
        for (link, allowed) in [("https://laminate.one/filmlab", true), ("https://ericxu.me/apps/filmlab", true),
                                ("https://www.ericxu.me/apps/filmlab", true),
                                ("https://github.com/xiaoxu777/FilmLab/releases/latest", true),
                                ("https://filmlab-releases.oss-cn-hongkong.aliyuncs.com/index.html", true),
                                ("http://laminate.one/filmlab", false), ("https://laminate.one.evil.example/", false),
                                ("https://github.com/someone/FilmLab", false), ("https://github.com/xiaoxu777/FilmLabX", false),
                                ("https://evil.example/apps/filmlab", false)] {
            expect(FilmLabUpdateConfig.allowedPage(URL(string: link)!) == allowed, "page allowed: \(link) \(allowed)")
        }
        func feed(_ items: String) -> Data {
            Data("<rss xmlns:sparkle=\"http://www.andymatuschak.org/xml-namespaces/sparkle\"><channel>\(items)</channel></rss>".utf8)
        }
        let informational = try FilmLabAppcast.parse(feed("""
            <item><sparkle:version>9</sparkle:version><sparkle:shortVersionString>2.9.0</sparkle:shortVersionString>
            <sparkle:informationalUpdate/><link>https://laminate.one/filmlab</link>
            <description>请到官网下载</description></item>
            """))
        expect(informational.count == 1 && informational[0].page?.absoluteString == "https://laminate.one/filmlab"
               && informational[0].build == "9" && informational[0].notes == ["请到官网下载"], "informational item carries its page")
        for bad in ["https://evil.example/filmlab", "http://laminate.one/filmlab", ""] {
            let parsed = try? FilmLabAppcast.parse(feed(
                "<item><sparkle:version>9</sparkle:version><sparkle:informationalUpdate/><link>\(bad)</link></item>"))
            expect(parsed == nil || parsed!.isEmpty, "informational item with page \(bad.debugDescription) is dropped")
        }
        let ordinary = try FilmLabAppcast.parse(feed("""
            <item><sparkle:version>9</sparkle:version><link>https://laminate.one/filmlab</link>
            <enclosure url="https://example.invalid/u.zip" length="5" sparkle:edSignature="\(Data(count: 64).base64EncodedString())"/></item>
            """))
        expect(ordinary.count == 1 && ordinary[0].page == nil, "an ordinary release with a link still installs")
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
        let mirrorFeed = URL(string: "https://filmlab-releases.oss-cn-hongkong.aliyuncs.com/updates.xml")!
        // 2.8.3 and later read updates.xml; appcast.xml is the frozen notice that apps before 2.8.3 read.
        expect(FilmLabUpdateConfig.mirrorFeed == mirrorFeed, "the mirror feed is updates.xml")
        expect(FilmLabUpdateConfig.feed.absoluteString == "https://github.com/xiaoxu777/FilmLab/releases/latest/download/updates.xml",
               "the GitHub feed is the latest release's updates.xml")
        expect(![FilmLabUpdateConfig.mirrorFeed, FilmLabUpdateConfig.feed].contains { $0.lastPathComponent == "appcast.xml" },
               "no feed is appcast.xml, the notice older apps read")
        let githubFeed = FilmLabUpdateConfig.feed
        let customFeed = URL(string: "https://check.invalid/appcast.xml")!
        func appcast(_ build: String) -> Data {
            Data("""
            <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
            <channel><item><sparkle:version>\(build)</sparkle:version>
            <sparkle:shortVersionString>2.10</sparkle:shortVersionString>
            <enclosure url="https://example.invalid/update.zip" length="\(bytes.count)" sparkle:edSignature="\(signature)"/>
            </item></channel></rss>
            """.utf8)
        }
        let currentFeed = appcast("1")
        let newFeed = appcast("2")
        let newerFeed = appcast("3")
        func fetch(_ override: URL? = nil) async throws -> [FilmLabUpdateItem] {
            try await FilmLabDefaultUpdateBackend.fetch(publicKeys: [publicKey], feedOverride: override,
                runningBuild: "1", runningVersion: "2.10", system: "27", configuration: StubUpdateRequest.configuration,
                mirrorTimeout: 0.05, githubTimeout: 1)
        }
        for (name, mirror, github, build, requests): (String, StubUpdateRequest.Reply, StubUpdateRequest.Reply, String?, [URL]) in [
            ("mirror good", .response(200, newFeed), .response(200, newerFeed), "2", [mirrorFeed]),
            ("mirror timeout", .hold, .response(200, newerFeed), "3", [mirrorFeed, githubFeed]),
            ("mirror 404", .response(404, Data()), .response(200, newerFeed), "3", [mirrorFeed, githubFeed]),
            ("mirror invalid XML", .response(200, Data("<rss>".utf8)), .response(200, newerFeed), "3", [mirrorFeed, githubFeed]),
            ("mirror returns HTML", .response(200, Data("<html/>".utf8)), .response(200, newerFeed), "3", [mirrorFeed, githubFeed]),
            ("mirror stale, GitHub newer", .response(200, currentFeed), .response(200, newerFeed), "3", [mirrorFeed, githubFeed]),
            ("mirror current, GitHub fails", .response(200, currentFeed), .response(503, Data()), "1", [mirrorFeed, githubFeed]),
            ("both feeds fail", .response(404, Data()), .response(503, Data()), nil, [mirrorFeed, githubFeed])
        ] {
            StubUpdateRequest.reset([mirrorFeed: [mirror], githubFeed: [github]])
            do {
                let items = try await fetch()
                expect(build != nil && items.first?.build == build, name + ": result")
            } catch { expect(build == nil, name + ": \(error)") }
            expect(StubUpdateRequest.requests.value == requests, name + ": request order")
        }
        StubUpdateRequest.reset([customFeed: [.response(200, currentFeed)]])
        let overridden = try await fetch(customFeed)
        expect(overridden.first?.build == "1" && StubUpdateRequest.requests.value == [customFeed], "feed override is exclusive")
        StubUpdateRequest.reset([mirrorFeed: [.hold]])
        let check = Task { try await fetch() }
        await waitFor { !StubUpdateRequest.requests.value.isEmpty }
        check.cancel()
        do { _ = try await check.value; expect(false, "feed cancellation throws") }
        catch { expect(error is CancellationError, "feed cancellation stays cancellation") }
        expect(StubUpdateRequest.requests.value == [mirrorFeed], "cancelled check never asks GitHub")
        expect(FilmLabUpdateInstall.validArchive(bytes, signature: signature, publicKeys: [publicKey]), "valid archive signature")
        expect(!FilmLabUpdateInstall.validArchive(bytes + Data([0]), signature: signature, publicKeys: [publicKey]), "tampered archive refused")
        expect(!FilmLabUpdateInstall.validArchive(bytes, signature: signature,
                 publicKeys: [Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()]), "wrong archive key refused")
        expect(!FilmLabUpdateInstall.validArchive(bytes, signature: "bad", publicKeys: [publicKey]), "malformed signature refused")
        // Key rotation (2026-12-19): the 2.x key's private half was lost with a returned Mac. Any trusted key may sign a
        // release; the app ships a main and a spare key, and no longer trusts the lost one.
        let spare = Curve25519.Signing.PrivateKey()
        let spareSignature = try spare.signature(for: bytes).base64EncodedString()
        let spareKey = spare.publicKey.rawRepresentation.base64EncodedString()
        expect(FilmLabUpdateInstall.validArchive(bytes, signature: spareSignature, publicKeys: [publicKey, spareKey]),
               "spare key's signature accepted")
        expect(FilmLabUpdateInstall.validArchive(bytes, signature: signature, publicKeys: ["not a key", publicKey]),
               "a malformed entry does not hide a good key")
        expect(!FilmLabUpdateInstall.validArchive(bytes, signature: spareSignature, publicKeys: [publicKey]),
               "a key the app does not list is refused")
        expect(!FilmLabUpdateInstall.validArchive(bytes, signature: signature, publicKeys: []), "no keys refuses")
        let shipped = FilmLabUpdateKey.publicKeys
        expect(shipped.count >= 2 && Set(shipped).count == shipped.count, "app ships a main and a spare key")
        expect(shipped.allSatisfy { Data(base64Encoded: $0).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) } != nil },
               "shipped keys are Ed25519 public keys")
        expect(!shipped.contains("k8KymbIEXT7FxQVgd3F49gTN+QCjKesTxIffOPBAKjs="), "the lost 2.x key is no longer trusted")
        do {
            _ = try await FilmLabDefaultUpdateBackend.fetch(publicKeys: [], feedOverride: customFeed, runningBuild: "1",
                runningVersion: "2.10", system: "27", configuration: StubUpdateRequest.configuration)
            expect(false, "a build with no keys does not check")
        } catch { expect((error as? FilmLabUpdateFailure)?.detail == "no public key", "a build with no keys does not check") }
        let registry = root.appendingPathComponent("ledger")
        let installed = root.appendingPathComponent("installed.app")
        try fm.createDirectory(at: installed, withIntermediateDirectories: true)
        try Data("original".utf8).write(to: installed.appendingPathComponent("unchanged"))
        var release = item(); release.signature = signature; release.length = Int64(bytes.count)
        func prepare(_ release: FilmLabUpdateItem, data: Data) async throws -> FilmLabUpdateStaged {
            try await FilmLabUpdateInstall.prepare(release, progress: { _ in }, verifying: {}, installed: installed,
                runningBuild: "1", runningVersion: "2.9", publicKeys: [publicKey], registry: registry,
                bundleIdentifier: "com.filmlab.test.payload", probe: noProbe, transfer: { _, target, _ in try data.write(to: target) })
        }
        let staged = try await prepare(release, data: bytes)
        expect(fm.fileExists(atPath: staged.app.path), "valid signed archive stages")
        let workVolume = try fm.attributesOfFileSystem(forPath: staged.work.path)[.systemNumber] as? NSNumber
        let appVolume = try fm.attributesOfFileSystem(forPath: installed.path)[.systemNumber] as? NSNumber
        expect(workVolume != nil && workVolume == appVolume, "staging stays on installed app's volume")
        expect(Log.messages.value.contains("update: running build is ad-hoc; team check skipped"), "ad-hoc team skip logged")
        FilmLabUpdateWork.remove(staged.work, registry: registry)
        var spareRelease = release; spareRelease.signature = spareSignature
        let spareStaged = try await FilmLabUpdateInstall.prepare(spareRelease, progress: { _ in }, verifying: {}, installed: installed,
            runningBuild: "1", runningVersion: "2.9", publicKeys: [publicKey, spareKey], registry: registry,
            bundleIdentifier: "com.filmlab.test.payload", probe: noProbe, transfer: { _, target, _ in try bytes.write(to: target) })
        expect(fm.fileExists(atPath: spareStaged.app.path), "release signed by the spare key stages")
        FilmLabUpdateWork.remove(spareStaged.work, registry: registry)
        do {
            _ = try await FilmLabUpdateInstall.prepare(release, progress: { _ in }, verifying: {}, installed: installed,
                runningBuild: "1", runningVersion: "2.9", publicKeys: ["not a key"], registry: registry,
                bundleIdentifier: "com.filmlab.test.payload", probe: noProbe, transfer: { _, target, _ in try bytes.write(to: target) })
            expect(false, "no valid key refuses before downloading")
        } catch { expect((error as? FilmLabUpdateFailure)?.detail == "no public key", "no valid key refuses before downloading") }
        let failedWork = Locked<URL?>(nil)
        var changed = bytes; changed[0] ^= 1
        let tampered = changed
        let mirrorZip = URL(string: "https://filmlab-releases.oss-cn-hongkong.aliyuncs.com/releases/filmlab-v2.10/FilmLab-2.10.zip")!
        let githubZip = URL(string: "https://github.com/xiaoxu777/FilmLab/releases/download/filmlab-v2.10/FilmLab-2.10.zip")!
        var mirrored = release; mirrored.url = mirrorZip
        expect(FilmLabUpdateConfig.archiveSources(mirrored, feedOverride: nil) == [mirrorZip, githubZip],
               "mirror enclosure is deduplicated")
        expect(FilmLabUpdateConfig.archiveSources(release, feedOverride: nil) == [mirrorZip, release.url, githubZip],
               "zip candidate order")
        expect(FilmLabUpdateConfig.archiveSources(release, feedOverride: customFeed) == [release.url],
               "check copy downloads only from its enclosure")
        for unsafeVersion in ["2", "v2.10", "2.10/other", "2.10\n", "1.2.3.4"] {
            var unsafe = release; unsafe.version = unsafeVersion
            expect(FilmLabUpdateConfig.archiveSources(unsafe, feedOverride: nil) == [release.url], "no derived path for \(unsafeVersion.debugDescription)")
        }
        let stubTransfer: @Sendable (URL, URL, @escaping @Sendable (Double) -> Void) async throws -> Void = { url, target, progress in
            try await FilmLabUpdateInstall.download(url, to: target, progress: progress,
                configuration: StubUpdateRequest.configuration, retryPause: .milliseconds(5))
        }
        func prepareStubbed(_ release: FilmLabUpdateItem, feedOverride: URL? = nil) async throws -> FilmLabUpdateStaged {
            try await FilmLabUpdateInstall.prepare(release, progress: { _ in }, verifying: {}, installed: installed,
                runningBuild: "1", runningVersion: "2.9", publicKeys: [publicKey], registry: registry,
                bundleIdentifier: "com.filmlab.test.payload", feedOverride: feedOverride, probe: noProbe, transfer: stubTransfer)
        }
        StubUpdateRequest.reset([mirrorZip: [.response(200, tampered)], githubZip: [.response(200, bytes)]])
        let fallback = try await prepareStubbed(mirrored)
        expect(fm.fileExists(atPath: fallback.app.path), "corrupt mirror falls back to valid GitHub zip")
        expect(StubUpdateRequest.requests.value == [mirrorZip, githubZip], "corrupt mirror is discarded before trying GitHub")
        FilmLabUpdateWork.remove(fallback.work, registry: registry)

        StubUpdateRequest.reset([mirrorZip: [.response(200, tampered)], githubZip: [.response(404, Data())]])
        do { _ = try await prepareStubbed(mirrored); expect(false, "bad download message survives HTTP fallback failure") }
        catch { expect((error as? FilmLabUpdateFailure)?.detail == "EdDSA signature does not match",
                       "bad download message survives HTTP fallback failure") }
        StubUpdateRequest.reset([mirrorZip: [.response(403, Data("denied".utf8))], githubZip: [.response(404, Data())]])
        let rejectedAt = ContinuousClock.now
        do { _ = try await prepareStubbed(mirrored); expect(false, "unavailable download fails") }
        catch { expect((error as? FilmLabUpdateFailure)?.message.hasPrefix("The update could not be downloaded.") == true,
                       "unavailable download uses existing message") }
        expect(ContinuousClock.now - rejectedAt < .seconds(2) && StubUpdateRequest.requests.value == [mirrorZip, githubZip],
               "HTTP errors fail over without retries")
        StubUpdateRequest.reset([mirrorZip: [.failed(.timedOut)], githubZip: [.response(200, bytes)]])
        let afterTimeout = try await prepareStubbed(mirrored)
        expect(StubUpdateRequest.requests.value == [mirrorZip, githubZip], "download timeout immediately switches source")
        FilmLabUpdateWork.remove(afterTimeout.work, registry: registry)
        // The mirror may lose a zip (only the current release is kept there): a 404 must reach GitHub.
        StubUpdateRequest.reset([mirrorZip: [.response(404, Data("NoSuchKey".utf8))], githubZip: [.response(200, bytes)]])
        let after404 = try await prepareStubbed(mirrored)
        expect(fm.fileExists(atPath: after404.app.path) && StubUpdateRequest.requests.value == [mirrorZip, githubZip],
               "missing mirror zip (404) falls back to the GitHub zip")
        FilmLabUpdateWork.remove(after404.work, registry: registry)

        let restarted = root.appendingPathComponent("restarted.zip")
        StubUpdateRequest.reset([mirrorZip: [.interrupted, .response(200, bytes)]])
        try await stubTransfer(mirrorZip, restarted, { _ in })
        let restartedBytes = try Data(contentsOf: restarted)
        expect(StubUpdateRequest.requests.value == [mirrorZip, mirrorZip] && restartedBytes == bytes,
               "interruption without resume data starts the same source again")
        StubUpdateRequest.reset([mirrorZip: Array(repeating: .interrupted, count: 5)])
        do { try await stubTransfer(mirrorZip, restarted, { _ in }); expect(false, "retry budget is finite") }
        catch { expect(StubUpdateRequest.requests.value == Array(repeating: mirrorZip, count: 4), "at most three retries per source") }

        StubUpdateRequest.reset([mirrorZip: [.interrupted]])
        let pausingWork = Locked<URL?>(nil)
        let pausingRelease = mirrored
        let pause = Task {
            try await FilmLabUpdateInstall.prepare(pausingRelease, progress: { _ in }, verifying: {},
                installed: installed, runningBuild: "1", runningVersion: "2.9", publicKeys: [publicKey], registry: registry,
                probe: noProbe, transfer: { url, target, progress in
                    pausingWork.mutate { $0 = target.deletingLastPathComponent() }
                    try await FilmLabUpdateInstall.download(url, to: target, progress: progress,
                        configuration: StubUpdateRequest.configuration, retryPause: .seconds(10))
                })
        }
        await waitFor { StubUpdateRequest.requests.value == [mirrorZip] }
        try await Task.sleep(for: .milliseconds(100))
        let cancelledAt = ContinuousClock.now
        pause.cancel()
        do { _ = try await pause.value; expect(false, "cancel during retry pause throws") }
        catch { expect(error is CancellationError && ContinuousClock.now - cancelledAt < .seconds(2), "retry pause cancels promptly") }
        expect(StubUpdateRequest.requests.value == [mirrorZip], "cancellation in pause skips every remaining request")
        expect(pausingWork.value.map { !fm.fileExists(atPath: $0.path) } == true, "pause cancellation removes work")

        StubUpdateRequest.reset([:])
        for https in [mirrorZip, release.url, githubZip] {
            let insecure = URL(string: https.absoluteString.replacingOccurrences(of: "https://", with: "http://"))!
            do { try await stubTransfer(insecure, restarted, { _ in }); expect(false, "HTTP source rejected") }
            catch { expect((error as? URLError)?.code == .unsupportedURL, "HTTP source rejected: \(insecure.host!)") }
            let session = URLSession(configuration: StubUpdateRequest.configuration)
            let redirect = HTTPURLResponse(url: https, statusCode: 302, httpVersion: nil, headerFields: nil)!
            FilmLabUpdateRedirects(allowLocalHTTP: true).urlSession(session, task: session.dataTask(with: https),
                willPerformHTTPRedirection: redirect, newRequest: URLRequest(url: URL(string: "http://127.0.0.1/zip")!)) {
                    expect($0 == nil, "HTTPS cannot redirect to HTTP, including in check copies")
                }
            session.invalidateAndCancel()
        }
        expect(StubUpdateRequest.requests.value.isEmpty, "HTTP rejected before starting any transfer")

        do {
            let fixture = root.appendingPathComponent("resume-source")
            let requestLog = root.appendingPathComponent("resume-requests")
            let resumed = root.appendingPathComponent("resumed.zip")
            let data = Data((0..<1_048_576).map { index in
                UInt8(truncatingIfNeeded: index ^ (index >> 8) ^ (index >> 16))
            })
            try data.write(to: fixture)
            let stdout = Pipe()
            let server = Process()
            server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            server.arguments = ["python3", "-u", "-c", resumeServer, fixture.path, requestLog.path]
            server.standardOutput = stdout
            server.standardError = FileHandle.nullDevice
            try server.run()
            defer {
                if server.isRunning { server.terminate() }
                server.waitUntilExit()
            }
            let address = String(decoding: stdout.fileHandleForReading.availableData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if address.hasPrefix("blocked:") {
                print("  SKIP  native Range resume and socket stall: \(address)")
            } else if let port = UInt16(address) {
                let url = URL(string: "http://127.0.0.1:\(port)/resume.zip")!
                try await FilmLabUpdateInstall.download(url, to: resumed, progress: { _ in }, idleTimeout: 2,
                                                        retryPause: .milliseconds(10), allowLocalHTTP: true)
                let requests = try String(contentsOf: requestLog, encoding: .utf8).split(separator: "\n")
                let range = requests.last?.split(separator: " ").last
                expect(requests.first == "/resume.zip -" && range?.hasPrefix("bytes=") == true && range != "bytes=0-",
                       "interrupted download resumes with a nonzero Range request: \(requests)")
                expect(try Data(contentsOf: resumed) == data, "resumed download matches every original byte")
                let stallURL = url.deletingLastPathComponent().appendingPathComponent("stall.zip")
                let started = ContinuousClock.now
                do {
                    try await FilmLabUpdateInstall.download(stallURL, to: restarted, progress: { _ in }, idleTimeout: 1,
                                                            retryPause: .milliseconds(10), allowLocalHTTP: true)
                    expect(false, "socket stall must fail")
                } catch {
                    expect((error as? URLError)?.code == .timedOut && ContinuousClock.now - started < .seconds(5),
                           "a source that keeps stalling yields after one resume")
                }
                func asked(_ path: String) throws -> [String] {
                    try String(contentsOf: requestLog, encoding: .utf8).split(separator: "\n")
                        .filter { $0.hasPrefix(path + " ") }.map { String($0.split(separator: " ")[1]) }
                }
                let stalls = try asked("/stall.zip")
                expect(stalls.count == 2 && stalls.last?.hasPrefix("bytes=") == true, "one resume after a stall: \(stalls)")
                let stallOnce = root.appendingPathComponent("stall-once.zip")
                try await FilmLabUpdateInstall.download(url.deletingLastPathComponent().appendingPathComponent("stall-once.zip"),
                                                        to: stallOnce, progress: { _ in }, idleTimeout: 1,
                                                        retryPause: .milliseconds(10), allowLocalHTTP: true)
                let continued = try asked("/stall-once.zip")
                expect(continued.count == 2 && continued.last?.hasPrefix("bytes=") == true,
                       "a stalled download continues with a Range request: \(continued)")
                expect(try Data(contentsOf: stallOnce) == data, "a continued stall matches every original byte")
            } else {
                expect(false, "localhost test server did not report a port")
            }
        } catch { expect(false, "native Range resume and socket stall: \(error)") }

        // Choosing the faster source: pure ranking and switching first, then real loopback servers of different speeds.
        do {
            let a = URL(string: "https://a.invalid/z")!, b = URL(string: "https://b.invalid/z")!, c = URL(string: "https://c.invalid/z")!
            func p(_ url: URL, _ bytes: Int64, _ first: Double?, _ last: Double?, finished: Bool = false, failed: Bool = false)
                -> FilmLabUpdateProbe {
                FilmLabUpdateProbe(url: url, bytes: bytes, firstByte: first, lastByte: last, finished: finished, failed: failed)
            }
            let rank = FilmLabUpdateSourceProbe.rank
            expect(rank([a, b], [p(a, 1000, 0.1, 1.1, finished: true), p(b, 1000, 0.1, 0.2, finished: true)], 100_000) == [b, a],
                   "rank: the faster finished probe first")
            expect(rank([a, b], [p(a, 100, 0.1, 5), p(b, 500, 0.1, 5)], 100_000) == [b, a],
                   "rank: no probe finished, more bytes first")
            expect(rank([a, b, c], [p(a, 0, nil, nil), p(b, 0, nil, nil), p(c, 0, nil, nil)], 100_000) == [a, b, c],
                   "rank: nothing arrived keeps today's order")
            expect(rank([a, b], [p(a, 0, nil, nil, failed: true), p(b, 0, nil, nil)], 100_000) == [b, a], "rank: failed source last")
            expect(rank([a, b, c], [p(a, 400, 0.1, 5), p(b, 0, nil, nil, failed: true), p(c, 1000, 0.2, 0.4, finished: true)], 100_000)
                   == [c, a, b], "rank: finished, then partial, then failed")
            expect(rank([a, b], [], 100_000) == [a, b], "rank: no probes keeps today's order")
            expect(p(a, 1000, 0.5, 0.5, finished: true).estimate(100_000) != nil, "a probe in one burst still has a pace")

            // 100 MB; the other source would take 10 s in all.
            func judge(_ steps: [(Double, Double)], alternative: Double? = 10, window: Double = 10) -> Int? {
                var j = FilmLabUpdateSwitchJudge(length: 100_000_000, alternative: alternative, window: window)
                return steps.firstIndex { j.shouldSwitch(at: $0.0, fraction: $0.1) }
            }
            let crawl = (1...30).map { (Double($0), Double($0) * 0.001) }         // 0.1 MB/s: 1000 s left
            expect(judge(crawl) == 9, "switch: a crawl is judged at 10 s, not before")
            expect(judge(crawl, alternative: nil) == nil, "switch: never without a probed alternative")
            let steady = (1...30).map { (Double($0), Double($0) * 0.05) }          // 5 MB/s: 10 s left at 10 s, under 2 x 10 s
            expect(judge(steady) == nil, "switch: a pace within twice the other source's stays")
            // 8 MB/s with a 3 s pause inside the window: 7.9 s left at 10 s.
            var dip: [(Double, Double)] = []
            for i in 1...30 {
                let t = Double(i)
                dip.append((t, t <= 5 ? 0.08 * t : t <= 8 ? 0.4 : 0.4 + 0.08 * (t - 8)))
            }
            expect(judge(dip) == nil, "switch: a short dip does not decide")
            // 10 MB/s, restarted from zero at 5 s: the most that arrived counts, and the pace is regained.
            var restart: [(Double, Double)] = []
            for i in 1...30 {
                let t = Double(i)
                restart.append((t, t < 5 ? 0.1 * t : 0.1 * (t - 5)))
            }
            expect(judge(restart) == nil, "switch: a restart that regains pace is not negative speed")
        }

        do {
            let fixture = root.appendingPathComponent("speed-source")
            let speedLog = root.appendingPathComponent("speed-requests")
            // A larger signed release than the 7 KB one above, so a probe asks for only part of it and a crawl lasts.
            let big = root.appendingPathComponent("big/payload.app")
            try fm.createDirectory(at: big.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: payload, to: big)
            try fm.createDirectory(at: big.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
            var padding = Data(count: 300_000)
            padding.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
            try padding.write(to: big.appendingPathComponent("Contents/Resources/padding"))
            _ = FilmLabUpdateInstall.run("/usr/bin/codesign", ["--force", "--sign", "-", big.path])
            let bigZip = root.appendingPathComponent("big.zip")
            _ = FilmLabUpdateInstall.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", big.path, bigZip.path])
            let bigBytes = try Data(contentsOf: bigZip)
            var bigRelease = mirrored
            bigRelease.length = Int64(bigBytes.count)
            bigRelease.signature = try key.signature(for: bigBytes).base64EncodedString()
            try bigBytes.write(to: fixture)
            let stdout = Pipe()
            let server = Process()
            server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            server.arguments = ["python3", "-u", "-c", speedServer, fixture.path, speedLog.path]
            server.standardOutput = stdout
            server.standardError = FileHandle.nullDevice
            try server.run()
            defer {
                if server.isRunning { server.terminate() }
                server.waitUntilExit()
            }
            let ports = String(decoding: stdout.fileHandleForReading.availableData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").compactMap { UInt16($0) }
            if ports.count != 2 {
                print("  SKIP  choosing the faster source on loopback: \(ports)")
            } else {
                let base = "http://127.0.0.1:\(ports[0])"
                @Sendable func local(_ path: String) -> URL { URL(string: base + path)! }
                let dead = URL(string: "http://127.0.0.1:\(ports[1])/dead.zip")!
                func logged() -> [String] {
                    ((try? String(contentsOf: speedLog, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
                }
                func measure(_ urls: [URL], limit: TimeInterval = 2) async throws -> [FilmLabUpdateProbe] {
                    try await FilmLabUpdateSourceProbe.measure(urls, bytes: 8192, limit: limit, allowLocalHTTP: true)
                }
                let length = bigRelease.length
                for (name, mirror, github, first) in [("fast mirror", local("/fast/m.zip"), local("/slow/g.zip"), 0),
                                                      ("fast GitHub", local("/slow/m.zip"), local("/fast/g.zip"), 1)] {
                    let probes = try await measure([mirror, github])
                    let ranked = FilmLabUpdateSourceProbe.rank([mirror, github], probes, length: length)
                    expect(ranked.first == [mirror, github][first] && probes.allSatisfy { $0.finished && $0.bytes == 8192 },
                           "probe picks the \(name): \(probes.map(\.summary))")
                }
                let deadProbes = try await measure([dead, local("/fast/d.zip")])
                expect(deadProbes[0].failed && FilmLabUpdateSourceProbe.rank([dead, local("/fast/d.zip")], deadProbes, length: length)
                       == [local("/fast/d.zip"), dead], "a dead source is tried last: \(deadProbes.map(\.summary))")
                let norangeAt = ContinuousClock.now
                let norange = try await measure([local("/norange/n.zip")])
                expect(norange.first?.finished == true && norange.first?.bytes == 8192 && ContinuousClock.now - norangeAt < .seconds(2),
                       "a source that ignores Range is cut off at the probe's size: \(norange.map(\.summary))")
                await waitFor { logged().contains { $0.hasPrefix("norange sent") } }
                let sent = logged().first { $0.hasPrefix("norange sent") } ?? "none"
                expect(sent.hasSuffix(" cut") && (Int(sent.split(separator: " ")[2]) ?? .max) < 32 << 20,
                       "the probe never fetches the whole file: \(sent)")
                let silentAt = ContinuousClock.now
                let silent = try await measure([local("/hold/1.zip"), local("/hold/2.zip")], limit: 0.5)
                expect(silent.allSatisfy { !$0.finished && $0.bytes == 0 } && ContinuousClock.now - silentAt < .seconds(2)
                       && FilmLabUpdateSourceProbe.rank(silent.map(\.url), silent, length: length) == silent.map(\.url),
                       "probes that hear nothing keep today's order within the limit")

                // prepare() end to end, with the release's https sources mapped onto loopback paths.
                func mapped(_ map: [URL: URL], probe: (([URL]) async throws -> [FilmLabUpdateProbe])? = nil,
                            window: Double = 10) async throws -> FilmLabUpdateStaged {
                    let realProbe: @Sendable ([URL]) async throws -> [FilmLabUpdateProbe] = { urls in
                        let probes = try await FilmLabUpdateSourceProbe.measure(urls.map { map[$0]! }, bytes: 8192, limit: 2,
                                                                                 allowLocalHTTP: true)
                        return zip(urls, probes).map { url, p in
                            FilmLabUpdateProbe(url: url, bytes: p.bytes, firstByte: p.firstByte, lastByte: p.lastByte,
                                               finished: p.finished, failed: p.failed)
                        }
                    }
                    let chosenProbe = probe.map { given in { @Sendable urls in try await given(urls) } as @Sendable ([URL]) async throws -> [FilmLabUpdateProbe] }
                    return try await FilmLabUpdateInstall.prepare(bigRelease, progress: { _ in }, verifying: {}, installed: installed,
                        runningBuild: "1", runningVersion: "2.9", publicKeys: [publicKey], registry: registry,
                        bundleIdentifier: "com.filmlab.test.payload", probe: chosenProbe ?? realProbe, switchWindow: window,
                        transfer: { url, target, progress in
                            try await FilmLabUpdateInstall.download(map[url]!, to: target, progress: progress,
                                                                    retryPause: .milliseconds(10), allowLocalHTTP: true)
                        })
                }
                func downloads(_ prefix: String) -> Int { logged().filter { $0.hasPrefix(prefix) && $0.hasSuffix(" -") }.count }

                let chosen = try await mapped([mirrorZip: local("/slow/p1.zip"), githubZip: local("/fast/p1.zip")])
                expect(fm.fileExists(atPath: chosen.app.path) && downloads("/fast/p1.zip") == 1 && downloads("/slow/p1.zip") == 0,
                       "prepare downloads only from the faster source: \(logged().filter { $0.contains("p1") })")
                FilmLabUpdateWork.remove(chosen.work, registry: registry)

                // The crawl's probe is the faster; its download then crawls and yields once to the other source.
                let crawlFirst: ([URL]) async throws -> [FilmLabUpdateProbe] = { urls in
                    [FilmLabUpdateProbe(url: mirrorZip, bytes: 8192, firstByte: 0.001, lastByte: 0.002, finished: true),
                     FilmLabUpdateProbe(url: githubZip, bytes: 8192, firstByte: 0.01, lastByte: 0.02, finished: true)]
                        .filter { urls.contains($0.url) }
                }
                let switchedAt = ContinuousClock.now
                let switched = try await mapped([mirrorZip: local("/crawl/p2.zip"), githubZip: local("/fast/p2.zip")],
                                                probe: crawlFirst, window: 1)
                expect(fm.fileExists(atPath: switched.app.path) && downloads("/crawl/p2.zip") == 1 && downloads("/fast/p2.zip") == 1
                       && ContinuousClock.now - switchedAt < .seconds(6),
                       "a crawl switches once to the other source and the signed file stages: \(logged().filter { $0.contains("p2") })")
                FilmLabUpdateWork.remove(switched.work, registry: registry)

                let stuckWork = Locked<URL?>(nil)
                let stuck = Task {
                    try await FilmLabUpdateInstall.prepare(mirrored, progress: { _ in }, verifying: {}, installed: installed,
                        runningBuild: "1", runningVersion: "2.9", publicKeys: [publicKey], registry: registry,
                        probe: { urls in
                            try await FilmLabUpdateSourceProbe.measure([local("/hold/p3.zip"), local("/hold/p4.zip")], bytes: 8192,
                                                                       limit: 8, allowLocalHTTP: true)
                        },
                        transfer: { _, target, _ in stuckWork.mutate { $0 = target } })
                }
                await waitFor { logged().filter { $0.hasPrefix("/hold/p") }.count == 2 }
                let probeCancelledAt = ContinuousClock.now
                stuck.cancel()
                do { _ = try await stuck.value; expect(false, "cancel during the probe throws") }
                catch {
                    expect(error is CancellationError && ContinuousClock.now - probeCancelledAt < .seconds(1),
                           "cancel during the probe stops it at once: \(error)")
                }
                expect(stuckWork.value == nil, "cancel during the probe starts no download")
                expect((try fm.contentsOfDirectory(atPath: registry.path)).isEmpty, "cancel during the probe removes its work")
            }
        } catch { expect(false, "choosing the faster source: \(error)") }

        do {
            _ = try await FilmLabUpdateInstall.prepare(release, progress: { _ in }, verifying: {}, installed: installed,
                runningBuild: "1", runningVersion: "2.9", publicKeys: [publicKey], registry: registry,
                probe: noProbe, transfer: { _, target, _ in failedWork.mutate { $0 = target.deletingLastPathComponent() }; try tampered.write(to: target) })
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
                runningBuild: "1", runningVersion: "2.9", publicKeys: [publicKey], registry: registry,
                probe: noProbe, transfer: { url, target, progress in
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
        expect(model.downloadPage == FilmLabUpdateConfig.downloadPage, "a failed install offers the download page")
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

        // An informational offer opens its page and never downloads; a failed check shows no page.
        var pageItem = item("999999999999", "99"); pageItem.page = URL(string: "https://laminate.one/filmlab")
        let pageBackend = TestBackend(root: root, item: pageItem)
        let pageModel = FilmLabUpdater(backend: pageBackend, defaults: defaults)
        pageModel.check()
        await waitFor { !pageModel.isBusy }
        expect(pageModel.offer == pageItem && pageModel.downloadPage == pageItem.page, "informational offer opens its page")
        pageModel.install(pageItem)
        await waitFor { !pageModel.isBusy }
        expect(!pageBackend.calls.value.contains("prepare"), "informational offer never downloads")
        pageBackend.fetchFails = true
        pageModel.later()
        pageModel.check()
        await waitFor { !pageModel.isBusy }
        expect(pageModel.phase == .failed("offline") && pageModel.downloadPage == nil, "a failed check shows no download page")

        // What's New tracks its own seen version. The updater may only write its check timestamp.
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Mac/Update")
        let sources = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" && $0.lastPathComponent != "FilmLabWhatsNew.swift" }
        let text = try sources.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        let writes = text.components(separatedBy: "\n").filter { ($0.contains("UserDefaults.") || $0.contains("defaults.")) && ($0.contains(".set(") || $0.contains(".remove") || $0.contains(".register(") || $0.contains(".setPersistentDomain(") || $0.contains(".setVolatileDomain(")) }
        expect(writes.count == 1 && writes[0].contains("set(Date(), forKey: Self.lastCheckKey)"), "only defaults write is lastCheck")
        expect(text.contains("private static let lastCheckKey = \"filmlab.update.lastCheck\""), "lastCheck key unchanged")
        print("filmlab update checks: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
