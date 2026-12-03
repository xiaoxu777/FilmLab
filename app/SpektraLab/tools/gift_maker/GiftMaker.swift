import SwiftUI
import AppKit
import Darwin
import UserNotifications

private let accent = Color(red: 0.97, green: 0.69, blue: 0.40)

private enum Stage: String, CaseIterable {
    case wait, prepare, build, sign, notarize, dmg, restore

    var label: String {
        switch self {
        case .wait: "等一下"
        case .prepare: "准备"
        case .build: "构建"
        case .sign: "签名"
        case .notarize: "公证"
        case .dmg: "打包"
        case .restore: "收尾"
        }
    }
}

private enum JobStatus: Equatable {
    case queued, working(Stage), stopping, ready(URL), readyTest(URL), failed(String)

    var label: String {
        switch self {
        case .queued: "排队中"
        case let .working(stage): stage.label
        case .stopping: "收尾"
        case .ready: "已做好"
        case .readyTest: "测试版，不要发给朋友"
        case .failed: "没做成"
        }
    }
}

@MainActor
private final class GiftJob: ObservableObject, Identifiable {
    let id = UUID()
    let name: String
    let destination: URL
    let enqueued = Date()
    @Published var status = JobStatus.queued
    @Published var ended: Date?
    var pid: pid_t?
    var lastStage: Stage?
    var log: URL?
    var done: URL?
    var testGift: URL?
    var failure: String?
    var seconds: [String: String] = [:]
    var diagnostic = ""
    @Published var showsDiagnostic = false

    init(name: String, destination: URL) {
        self.name = name
        self.destination = destination
    }

    var timingSummary: String {
        let stages = Stage.allCases.map { ($0.rawValue, $0.label) } + [("total", "总共")]
        return stages.compactMap { key, label in seconds[key].map { "\(label) \($0) 秒" } }
            .joined(separator: " · ")
    }

    var progress: Double {
        switch status { case .ready, .readyTest: return 1; default: break }
        guard let lastStage, let index = Stage.allCases.firstIndex(of: lastStage) else { return 0 }
        return Double(index + 1) / Double(Stage.allCases.count + 1)
    }

    func receive(_ line: String) {
        if line.hasPrefix("@@step "), let stage = Stage(rawValue: String(line.dropFirst(7))) {
            lastStage = stage
            if status != .stopping { status = .working(stage) }
        } else if line.hasPrefix("@@time ") {
            let fields = line.dropFirst(7).split(separator: " ")
            if fields.count >= 2, let value = Double(fields[1]), value.isFinite, value >= 0 {
                seconds[String(fields[0])] = String(fields[1])
            }
        } else if line.hasPrefix("@@test /") {
            testGift = URL(fileURLWithPath: String(line.dropFirst(7)))
        } else if line.hasPrefix("@@done /") {
            done = URL(fileURLWithPath: String(line.dropFirst(7)))
        } else if line.hasPrefix("@@fail ") {
            failure = String(line.dropFirst(7))
        } else if line.hasPrefix("Log: /") {
            log = URL(fileURLWithPath: String(line.dropFirst(5)))
        }
    }
}

// Make the shell the group leader before it executes. Its children then receive the
// same TERM on cancellation, even when two copies of the script are running.
private enum GiftScript {
    static func launch(root: String, name: String, destination: URL, pipe: Pipe) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?
        var attrs: posix_spawnattr_t?
        func check(_ code: Int32) throws {
            if code != 0 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }
        }
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawnattr_init(&attrs))
        defer { posix_spawnattr_destroy(&attrs) }
        try check(posix_spawnattr_setflags(&attrs, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)))
        try check(posix_spawnattr_setpgroup(&attrs, 0))
        try check(posix_spawn_file_actions_addchdir_np(&actions, root))
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        let writer = pipe.fileHandleForWriting.fileDescriptor
        try check(posix_spawn_file_actions_adddup2(&actions, writer, STDOUT_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions, writer, STDERR_FILENO))

        // Inherit FL_ADHOC and FL_NOTARIZE verbatim when the keeper supplies them.
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["LANG"] = "en_US.UTF-8"
        env["LC_ALL"] = "en_US.UTF-8"
        // --script PATH replaces tools/filmlab_gift.sh (checks with a stand-in script only).
        let args = CommandLine.arguments
        var script = root + "/tools/filmlab_gift.sh"
        if let at = args.firstIndex(of: "--script"), args.indices.contains(at + 1) { script = args[at + 1] }
        let arguments = ["/bin/zsh", script, name, "--out-dir", destination.path]
        var argv = arguments.map { strdup($0) }
        var envp = env.map { strdup("\($0.key)=\($0.value)") }
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        guard !argv.contains(nil), !envp.contains(nil) else { throw POSIXError(.ENOMEM) }
        argv.append(nil)
        envp.append(nil)
        var pid: pid_t = 0
        try check(posix_spawn(&pid, "/bin/zsh", &actions, &attrs, &argv, &envp))
        return pid
    }

    // The reader owns the pending bytes. A read can end inside a Chinese scalar.
    // Only protocol lines cross to the main actor. Keep one short diagnostic for
    // script failures before "Log:", and skip oversized non-protocol output.
    static func drain(_ reader: FileHandle, line: @escaping @Sendable (String) -> Void) -> String {
        var pending = Data()
        var oversized = false
        var diagnostic = ""
        func endLine() {
            if !oversized, !pending.isEmpty {
                let value = String(decoding: pending, as: UTF8.self)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                if value.hasPrefix("@@") || value.hasPrefix("Log: ") { line(value) }
                else { diagnostic = String(value.suffix(512)) }
            }
            pending.removeAll(keepingCapacity: true)
            oversized = false
        }
        while true {
            let bytes = reader.availableData
            if bytes.isEmpty { break }
            var start = bytes.startIndex
            while start < bytes.endIndex {
                let newline = bytes[start...].firstIndex(of: 10)
                let end = newline ?? bytes.endIndex
                if !oversized, pending.count + end - start <= 64 * 1024 {
                    pending.append(contentsOf: bytes[start..<end])
                } else { oversized = true }
                guard let newline else { break }
                endLine()
                start = newline + 1
            }
        }
        endLine()
        try? reader.close()
        return diagnostic
    }
}

@MainActor
private final class GiftState: ObservableObject {
    static let shared = GiftState()
    static let destinationPathKey = "giftOutputDirectoryPath"
    @Published private(set) var destination: URL
    @Published var name = ""
    @Published private(set) var jobs: [GiftJob] = []
    private var quitAfterCleanup = false
    private var didAutostart = false
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let args = CommandLine.arguments
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
        var isDirectory: ObjCBool = false
        if let at = args.firstIndex(of: "--out-dir"), args.indices.contains(at + 1) {
            destination = URL(fileURLWithPath: args[at + 1], isDirectory: true)
        } else if let path = defaults.string(forKey: Self.destinationPathKey),
                  FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
            destination = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            destination = desktop
        }
        if let at = args.firstIndex(of: "--name"), args.indices.contains(at + 1) {
            name = args[at + 1]
        }
    }

    func chooseDestination() {
        let panel = NSOpenPanel()
        panel.title = "存到哪里？"
        panel.prompt = "选择"
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = destination
        guard panel.runModal() == .OK, let url = panel.url else { return }
        destination = url
        defaults.set(url.path, forKey: Self.destinationPathKey)
    }

    var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var valid: Bool {
        let n = cleanName
        let forbidden = CharacterSet(charactersIn: "<>&$\\/:")
        return !n.isEmpty && !n.hasPrefix(".") && n.unicodeScalars.count <= 60
            && n.utf8.count <= 180 && !name.unicodeScalars.contains { scalar in
                if forbidden.contains(scalar) { return true }
                switch scalar.properties.generalCategory {
                // ZWJ and ZWNJ stay (emoji sequences, some scripts); other format characters (bidi, U+2060, BOM) go.
                case .format: return scalar.value != 0x200C && scalar.value != 0x200D
                case .control, .surrogate, .privateUse, .unassigned: return true
                default: return false
                }
            }
    }

    func autostart() {
        guard !didAutostart else { return }
        didAutostart = true
        if CommandLine.arguments.contains("--autostart") { enqueue() }
    }

    func enqueue() {
        guard valid, !quitAfterCleanup else { return }
        jobs.append(GiftJob(name: cleanName, destination: destination))
        name = ""
        fillSlots()
    }

    var hasWork: Bool { jobs.contains { $0.pid != nil || $0.status == .queued } }

    private func fillSlots() {
        guard !quitAfterCleanup else { return }
        while jobs.lazy.filter({ $0.pid != nil }).count < 2,
              let job = jobs.first(where: { $0.status == .queued }) {
            // --project-root PATH stands in for the baked-in path (checks only).
            let args = CommandLine.arguments
            let given = args.firstIndex(of: "--project-root").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
            guard let root = (Bundle.main.object(forInfoDictionaryKey: "FilmLabProjectPath") as? String) ?? given else {
                finish(job, status: .failed("找不到 FilmLab 工程路径。"))
                continue
            }
            let pipe = Pipe()
            do {
                job.pid = try GiftScript.launch(root: root, name: job.name, destination: job.destination, pipe: pipe)
            } catch {
                job.diagnostic = error.localizedDescription
                finish(job, status: .failed("无法启动打包脚本。"))
                continue
            }
            // posix_spawn duplicated the write end in the child; keeping ours would prevent EOF.
            try? pipe.fileHandleForWriting.close()
            job.status = .working(.wait)
            let reader = pipe.fileHandleForReading
            DispatchQueue.global(qos: .utility).async {
                let diagnostic = GiftScript.drain(reader) { line in
                    DispatchQueue.main.async { job.receive(line) }
                }
                DispatchQueue.main.async {
                    job.diagnostic = diagnostic
                    self.reap(job)
                }
            }
        }
    }

    private func reap(_ job: GiftJob) {
        guard let pid = job.pid else { return }
        // EOF can precede exit. Reap on the same actor that sends TERM so a live
        // row can never signal a PID already reaped and reused by another job.
        var status: Int32 = 0
        let result = waitpid(pid, &status, WNOHANG)
        if result == 0 || (result == -1 && errno == EINTR) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.reap(job) }
            return
        }
        job.pid = nil
        // A cancel that arrives after the script finished well changes nothing: the DMG exists.
        if result == pid, status == 0, job.failure == nil, let url = job.done,
           url.pathExtension.lowercased() == "dmg",
           (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            // Only the script's own @@test line marks a test gift; the file name is never consulted.
            finish(job, status: job.testGift == url ? .readyTest(url) : .ready(url))
        } else if job.status == .stopping {
            finish(job, status: .failed("已取消。"), notify: false)
        } else {
            finish(job, status: .failed(job.failure ?? "打包没有完成。"))
        }
        if quitAfterCleanup {
            if !hasWork { NSApp.reply(toApplicationShouldTerminate: true) }
        } else { fillSlots() }
    }

    private func finish(_ job: GiftJob, status: JobStatus, notify: Bool = true) {
        job.ended = Date()
        job.status = status
        if notify { GiftNotifications.shared.post(job) }
    }

    func cancel(_ job: GiftJob) {
        if job.status == .queued {
            jobs.removeAll { $0.id == job.id }
        } else if case .working = job.status, let pid = job.pid {
            job.status = .stopping
            kill(-pid, SIGTERM)
        }
    }

    fileprivate func seedForCheck(_ seeded: [GiftJob]) { jobs = seeded }
    fileprivate var checkJobs: [GiftJob] { jobs }

    func confirmQuit() -> NSApplication.TerminateReply {
        guard hasWork else { return .terminateNow }
        if quitAfterCleanup { return .terminateLater }
        let alert = NSAlert()
        alert.messageText = "还在打包，要停下吗？"
        alert.informativeText = "停下后会先收尾。"
        alert.addButton(withTitle: "继续打包")
        alert.addButton(withTitle: "停下")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        // Jobs may finish during the alert's nested run loop.
        quitAfterCleanup = true
        for job in jobs { cancel(job) }
        return hasWork ? .terminateLater : .terminateNow
    }
}

@MainActor
private final class GiftNotifications: NSObject, UNUserNotificationCenterDelegate {
    static let shared = GiftNotifications()
    private let disabled = CommandLine.arguments.contains("--no-notify")
    private var authorization: Task<Void, Never>?

    func configure() {
        guard !disabled, authorization == nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        authorization = Task {
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .notDetermined else { return }
            // Provisional delivery goes straight to Notification Center without a permission dialog.
            _ = try? await center.requestAuthorization(options: [.alert, .provisional])
        }
    }

    /// What would have been posted, kept while notifications are off (checks read it).
    var wouldPost: [String] = []

    func post(_ job: GiftJob) {
        configure()
        let content = UNMutableNotificationContent()
        switch job.status {
        case let .ready(url):
            // Use the same explicit switches passed to the script. A real recipient's
            // name can itself end in "-adhoc" or "-未公证".
            let mode = ProcessInfo.processInfo.environment
            let gift = mode["FL_ADHOC"] == "1" || mode["FL_NOTARIZE"] == "0" ? "测试版礼物" : "礼物"
            content.title = "给 \(job.name) 的\(gift)做好了"
            content.body = url.lastPathComponent
            content.userInfo = ["dmgPath": url.path]
        case let .failed(reason):
            content.title = "给 \(job.name) 的礼物没做成"
            content.body = reason
        default: return
        }
        if disabled {
            wouldPost.append("\(content.title) | \(content.body)")
            print("[notify] \(content.title) | \(content.body)")
            return
        }
        let request = UNNotificationRequest(identifier: job.id.uuidString, content: content, trigger: nil)
        Task {
            await authorization?.value
            let center = UNUserNotificationCenter.current()
            switch await center.notificationSettings().authorizationStatus {
            case .authorized, .provisional:
                do { try await center.add(request); return } catch {}
            default: break
            }
            NSApp.requestUserAttention(.informationalRequest)
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              let path = response.notification.request.content.userInfo["dmgPath"] as? String,
              FileManager.default.fileExists(atPath: path) else { return }
        await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
    }
}

@MainActor
private final class GiftDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        GiftNotifications.shared.configure()
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        GiftState.shared.confirmQuit()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if GiftState.shared.hasWork { NSApp.terminate(nil); return false }
        return true
    }
}

private struct WindowHook: NSViewRepresentable {
    let delegate: GiftDelegate
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            view.window?.delegate = delegate
            view.window?.title = "做一份礼物"
            view.window?.isRestorable = false
        }
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private struct JobRow: View {
    @ObservedObject var job: GiftJob
    let cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("给 \(job.name)").font(.system(size: 22, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text(job.status.label).foregroundStyle(accent)
                    .id(job.status.label).transition(.opacity)
                if let end = job.ended {
                    elapsed(end)
                } else {
                    TimelineView(.periodic(from: job.enqueued, by: 1)) { elapsed($0.date) }
                }
            }
            ProgressView(value: job.progress)
                .progressViewStyle(.linear).controlSize(.mini)
                .accessibilityLabel("制作进度").accessibilityValue(job.status.label)
                .animation(reduceMotion ? nil : .spring(response: 0.4), value: job.progress)
            if job.ended != nil, !job.timingSummary.isEmpty {
                Text(job.timingSummary).font(.system(size: 16)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            switch job.status {
            case let .readyTest(url):
                Text("这是测试版（未正式签名或未公证），只自己试用。").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path)
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .help(url.path)
            case let .ready(url):
                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path)
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    .help(url.path)
            case let .failed(reason):
                Text(reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("看日志") {
                    if let log = job.log, FileManager.default.fileExists(atPath: log.path),
                       NSWorkspace.shared.open(log) { return }
                    job.showsDiagnostic.toggle()
                }
                if job.showsDiagnostic {
                    Text(job.diagnostic.isEmpty ? "没有生成日志。" : job.diagnostic)
                        .foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .queued, .working:
                Button("取消", action: cancel)
            case .stopping:
                EmptyView()
            }
        }
        .font(.system(size: 19)).buttonStyle(.link)
        .padding(.vertical, 12)
        .animation(reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.48, dampingFraction: 0.82),
                   value: job.status)
    }

    private func elapsed(_ now: Date) -> some View {
        Text("\(max(0, Int(now.timeIntervalSince(job.enqueued)))) 秒")
            .monospacedDigit().foregroundStyle(.secondary)
            .accessibilityLabel("已用 \(max(0, Int(now.timeIntervalSince(job.enqueued)))) 秒")
    }
}

private struct GiftView: View {
    @ObservedObject var state: GiftState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("做一份礼物", systemImage: "gift.fill")
                .labelStyle(.titleAndIcon).font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.white, accent)
            HStack(spacing: 12) {
                Text("存到").foregroundStyle(.secondary)
                folderDetails(state.destination)
                Button("选择…", action: state.chooseDestination)
                    .controlSize(.large).fixedSize()
            }
            Text("朋友的名字").foregroundStyle(.secondary)
            HStack(spacing: 12) {
                TextField("名字", text: $state.name)
                    .textFieldStyle(.plain).font(.system(size: 24)).padding(12)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.12)))
                    .focused($nameFocused)
                    .onSubmit { enqueue() }
                Button(action: enqueue) {
                    Text("生成安装盘").fontWeight(.semibold).padding(.horizontal, 16).padding(.vertical, 14)
                        .background(accent.opacity(state.valid ? 1 : 0.35), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain).foregroundStyle(.black)
                .disabled(!state.valid).keyboardShortcut(.defaultAction)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(state.jobs) { job in
                        VStack(spacing: 0) {
                            JobRow(job: job) { state.cancel(job) }
                            Divider()
                        }
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .animation(reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.48, dampingFraction: 0.82),
                           value: state.jobs.map(\.id))
            }
        }
        .font(.system(size: 19)).padding(28)
        .frame(width: 520, height: 540, alignment: .topLeading)
        .background(Color(red: 0.085, green: 0.09, blue: 0.105))
        .preferredColorScheme(.dark).tint(accent)
        .onAppear { nameFocused = true; state.autostart() }
    }

    private func enqueue() {
        state.enqueue()
        nameFocused = true
    }
    private func folderName(_ folder: URL) -> String {
        let files = FileManager.default
        let canonical = folder.standardizedFileURL.resolvingSymlinksInPath().path
        if canonical == files.homeDirectoryForCurrentUser.standardizedFileURL.resolvingSymlinksInPath().path { return "个人" }
        let standard: [(FileManager.SearchPathDirectory, String)] = [
            (.desktopDirectory, "桌面"), (.downloadsDirectory, "下载"), (.documentDirectory, "文稿")
        ]
        for (directory, name) in standard {
            if let url = files.urls(for: directory, in: .userDomainMask).first,
               canonical == url.standardizedFileURL.resolvingSymlinksInPath().path { return name }
        }
        return folder.lastPathComponent
    }

    private func folderDetails(_ folder: URL) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(folderName(folder)).font(.system(size: 19, weight: .medium))
            Text((folder.path as NSString).abbreviatingWithTildeInPath)
                .font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .lineLimit(1).truncationMode(.middle)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .help(folder.path)
    }

}

struct GiftMakerApp: App {
    @NSApplicationDelegateAdaptor(GiftDelegate.self) private var delegate
    @StateObject private var state = GiftState.shared
    var body: some Scene {
        Window("做一份礼物", id: "gift") {
            GiftView(state: state).background(WindowHook(delegate: delegate))
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

// Check modes: no window, no Dock icon, no notification, no focus. `--render-states DIR` draws the real
// GiftView off-screen into PNGs; `--selftest-queue --script STUB` drives the real queue headless.
@main
enum GiftMakerEntry {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--render-states") || args.contains("--selftest-queue") {
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            let code: Int32 = MainActor.assumeIsolated {
                if let at = args.firstIndex(of: "--render-states"), args.indices.contains(at + 1) {
                    return GiftChecks.render(into: args[at + 1])
                }
                return GiftChecks.selftest()
            }
            exit(code)
        }
        GiftMakerApp.main()
    }
}

@MainActor
private enum GiftChecks {
    static func job(_ name: String, _ status: JobStatus, stage: Stage? = nil, seconds: [String: String] = [:],
                    age: TimeInterval = 40, failure: String? = nil) -> GiftJob {
        let dest = URL(fileURLWithPath: "/Users/demo/Desktop", isDirectory: true)
        let made = GiftJob(name: name, destination: dest)
        made.status = status; made.lastStage = stage; made.seconds = seconds
        if case .ready = status { made.ended = made.enqueued.addingTimeInterval(age) }
        if case .failed = status { made.ended = made.enqueued.addingTimeInterval(age) }
        made.log = nil
        return made
    }

    static func render(into folder: String) -> Int32 {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let dmg = URL(fileURLWithPath: "/Users/demo/Desktop/FilmLab-2.7.1-Vanessa-adhoc.dmg")
        let times = ["prepare": "0", "build": "0", "sign": "1", "dmg": "17", "total": "18"]
        let long = String(repeating: "一二三四五六七八九十", count: 6)
        let cases: [(String, String, [GiftJob])] = [
            ("empty", "", []),
            ("typed", "Vanessa", []),
            ("queue2", "", [job("Vanessa", .working(.build), stage: .build), job("小雨", .queued)]),
            ("building", "", [job("Vanessa", .working(.build), stage: .build, age: 95)]),
            ("done", "", [job("Vanessa", .ready(dmg), seconds: times), job("小雨", .working(.dmg), stage: .dmg)]),
            ("test", "", [job("Vanessa", .readyTest(dmg), seconds: times)]),
            ("emoji", "", [job("👩‍💻 🏳️‍🌈", .working(.build), stage: .build)]),
            ("failed", "", [job("Vanessa", .failed("没有找到 Developer ID，请先在这台电脑上装好证书。"), seconds: ["prepare": "0", "total": "1"], age: 2)]),
            ("long", "", [job(long, .working(.sign), stage: .sign)]),
        ]
        var failures: Int32 = 0
        for (label, typed, jobs) in cases {
            let state = GiftState(defaults: UserDefaults(suiteName: "gift-render-check") ?? .standard)
            state.name = typed
            state.seedForCheck(jobs)
            let host = NSHostingView(rootView: GiftView(state: state))
            host.frame = NSRect(x: 0, y: 0, width: 520, height: 540)
            // Never ordered in: a borderless window only gives the controls a place to lay out.
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: true)
            window.contentView = host
            window.appearance = NSAppearance(named: .darkAqua)
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { failures += 1; continue }
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let png = rep.representation(using: .png, properties: [:]) else { failures += 1; continue }
            let path = folder + "/maker-\(label).png"
            do { try png.write(to: URL(fileURLWithPath: path)); print("wrote \(path)") }
            catch { failures += 1; print("FAIL write \(path)") }
        }
        return failures
    }

    static func pump(_ seconds: Double, until condition: () -> Bool = { false }) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !condition() { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
    }

    static func selftest() -> Int32 {
        var failed = false
        func check(_ label: String, _ ok: Bool, _ detail: String = "") {
            print("\(ok ? "PASS" : "FAIL") \(label) \(detail)"); if !ok { failed = true }
        }
        let outArg = CommandLine.arguments.firstIndex(of: "--out-dir").flatMap { CommandLine.arguments.indices.contains($0 + 1) ? CommandLine.arguments[$0 + 1] : nil }
        let out = URL(fileURLWithPath: outArg ?? "/nonexistent", isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let state = GiftState(defaults: UserDefaults(suiteName: "gift-selftest-check") ?? .standard)
        // Needs FilmLabProjectPath in Info.plist; a bare binary has none, so give the queue a stand-in root.
        func add(_ name: String) { state.name = name; state.enqueue() }
        func find(_ name: String) -> GiftJob? { state.checkJobs.first { $0.name == name } }
        func settled(_ name: String) -> Bool {
            guard let status = find(name)?.status else { return false }
            switch status { case .ready, .failed: return true; default: return false }
        }
        let valid1: Bool = { state.name = "O'Connor"; let v = state.valid; state.name = "a/b"; let w = state.valid; state.name = ""; return v && !w }()
        check("validator: O'Connor ok, a/b refused", valid1)
        func valid(_ n: String) -> Bool { state.name = n; defer { state.name = "" }; return state.valid }
        check("validator: ZWJ emoji 👩‍💻 and 🏳️‍🌈 ok", valid("👩‍💻") && valid("🏳️‍🌈") && valid("a\u{200C}b"))
        check("validator: bidi, U+200E/F, U+2060, BOM refused",
              ["a\u{202E}b", "a\u{2066}b", "a\u{200E}b", "a\u{200F}b", "a\u{2060}b", "a\u{FEFF}b"].allSatisfy { !valid($0) })
        // (a) two at once, third waits
        add("slow1"); add("slow2"); add("slow3")
        pump(1.5)
        let running = state.checkJobs.filter { $0.pid != nil }.count
        check("(a) two run at once, third queued", running == 2 && find("slow3")?.status == .queued, "running=\(running)")
        // (b) cancel slow1 mid-build
        let workFile = out.appendingPathComponent("work-slow1.path")
        pump(3, until: { FileManager.default.fileExists(atPath: workFile.path) })
        let workPath = (try? String(contentsOf: workFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        check("(b) stub work dir exists before cancel", !workPath.isEmpty && FileManager.default.fileExists(atPath: workPath), workPath)
        let before = GiftNotifications.shared.wouldPost.count
        if let slow1 = find("slow1") { state.cancel(slow1) }
        pump(8, until: { settled("slow1") })
        var cancelled = false
        if case .failed(let reason)? = find("slow1")?.status { cancelled = reason == "已取消。" }
        check("(b) cancelled row ends 已取消, never ready", cancelled, "\(String(describing: find("slow1")?.status))")
        check("(b) temp dir removed after cancel", !workPath.isEmpty && !FileManager.default.fileExists(atPath: workPath))
        check("(b) no notification for a user cancel", GiftNotifications.shared.wouldPost.count == before)
        // the freed slot is taken by the waiting third job
        pump(3, until: { find("slow3")?.pid != nil })
        check("(b) waiting job starts when a slot frees", find("slow3")?.pid != nil)
        for name in ["slow2", "slow3"] { if let j = find(name) { state.cancel(j) } }
        pump(8, until: { settled("slow2") && settled("slow3") })
        // (c) failure, (d) no done / ghost done, (e) success
        add("fail1"); add("nodone"); pump(6, until: { settled("fail1") && settled("nodone") })
        add("ghost"); add("ok1"); pump(8, until: { settled("ghost") && settled("ok1") })
        if case .failed(let reason)? = find("fail1")?.status { check("(c) failed job shows the failure text", reason.contains("没有找到")) }
        else { check("(c) failed job is failed, not ready", false, "\(String(describing: find("fail1")?.status))") }
        if case .failed? = find("nodone")?.status { check("(d) exit 0 without @@done is failed", true) }
        else { check("(d) exit 0 without @@done is failed", false) }
        if case .failed? = find("ghost")?.status { check("(d) @@done pointing nowhere is failed", true) }
        else { check("(d) @@done pointing nowhere is failed", false) }
        if case .ready(let url)? = find("ok1")?.status { check("(e) success is ready with the file", url.pathExtension == "dmg", url.lastPathComponent) }
        else { check("(e) success is ready", false, "\(String(describing: find("ok1")?.status))") }
        // P2: only an @@test line makes a test gift; a late cancel after success keeps the ready result.
        add("test1"); add("late1"); pump(8, until: { settled("test1") })
        pump(2, until: { find("late1")?.testGift == nil && find("late1")?.done != nil })
        if let late = find("late1") { state.cancel(late) }
        pump(8, until: { settled("late1") })
        if case .readyTest(let url)? = find("test1")?.status { check("(P2) @@test gift is readyTest, with the file", url.pathExtension == "dmg") }
        else { check("(P2) @@test gift is readyTest", false, "\(String(describing: find("test1")?.status))") }
        if case .ready? = find("ok1")?.status { check("(P2) -adhoc file name without @@test stays plain ready", true) }
        else { check("(P2) -adhoc file name without @@test stays plain ready", false) }
        if case .ready? = find("late1")?.status { check("(P3-5) cancel after success keeps ready", true) }
        else { check("(P3-5) cancel after success keeps ready", false, "\(String(describing: find("late1")?.status))") }
        let posted = GiftNotifications.shared.wouldPost
        check("(P2) no 做好了 notification for the test gift", !posted.contains { $0.contains("test1") && $0.contains("做好了") })
        check("(f) notifications logged: 1 ready + 3 failed", posted.filter { $0.contains("做好了") }.count == 2 && posted.filter { $0.contains("没做成") }.count >= 3, "\(posted.count)")
        return failed ? 1 : 0
    }
}
