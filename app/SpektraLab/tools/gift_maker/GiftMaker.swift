import SwiftUI
import AppKit
import Darwin

@MainActor
final class GiftState: ObservableObject {
    static let shared = GiftState()
    static let destinationPathKey = "giftOutputDirectoryPath"
    @Published private(set) var destination: URL
    @Published var name = ""
    @Published var phase = "idle"
    @Published var running = false
    @Published var stopping = false
    @Published var started: Date?
    @Published var output: URL?
    @Published var failure = ""
    @Published var log: URL?
    private var process: Process?
    private var donePath: String?
    private var quitAfterCleanup = false
    private var didAutostart = false
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
        var isDirectory: ObjCBool = false
        if let path = defaults.string(forKey: Self.destinationPathKey),
           FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
            destination = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            destination = desktop
        }
        let args = CommandLine.arguments
        if let at = args.firstIndex(of: "--name"), args.indices.contains(at + 1) {
            name = args[at + 1]
        }
    }

    func chooseDestination() {
        guard !running else { return }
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
        let forbidden = CharacterSet(charactersIn: "\"'<>&$\\/:")
        return !n.isEmpty && !n.hasPrefix(".") && n.unicodeScalars.count <= 60
            && n.utf8.count <= 180 && !name.unicodeScalars.contains { scalar in
                if forbidden.contains(scalar) { return true }
                switch scalar.properties.generalCategory {
                case .control, .format, .surrogate, .privateUse, .unassigned: return true
                default: return false
                }
            }
    }

    func autostart() {
        guard !didAutostart else { return }
        didAutostart = true
        if CommandLine.arguments.contains("--autostart"), valid { start() }
    }

    func start() {
        guard valid, !running else { return }
        guard let root = Bundle.main.object(forInfoDictionaryKey: "FilmLabProjectPath") as? String else {
            failure = "找不到 FilmLab 工程路径。"; phase = "failure"; return
        }
        output = nil; failure = ""; log = nil; donePath = nil
        stopping = false; running = true; started = Date(); phase = "wait"
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/zsh")
        task.arguments = [root + "/tools/filmlab_gift.sh", cleanName, "--out-dir", destination.path]
        task.currentDirectoryURL = URL(fileURLWithPath: root)
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["LANG"] = "en_US.UTF-8"; env["LC_ALL"] = "en_US.UTF-8"
        task.environment = env
        let pipe = Pipe()
        task.standardOutput = pipe; task.standardError = pipe
        task.standardInput = FileHandle.nullDevice
        do { try task.run() }
        catch {
            running = false; phase = "failure"; failure = "无法启动打包脚本。"; return
        }
        process = task
        // Accumulate bytes, not Strings: a read may end halfway through a Chinese scalar.
        // Read to EOF before considering exit, so @@done cannot race terminationHandler.
        DispatchQueue.global(qos: .userInitiated).async {
            var pending = Data()
            let reader = pipe.fileHandleForReading
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                while let newline = pending.firstIndex(of: 10) {
                    let line = String(decoding: pending[..<newline], as: UTF8.self)
                    pending.removeSubrange(...newline)
                    DispatchQueue.main.async { self.receive(line) }
                }
            }
            if !pending.isEmpty {
                let line = String(decoding: pending, as: UTF8.self)
                DispatchQueue.main.async { self.receive(line) }
            }
            try? reader.close()
            task.waitUntilExit()
            let status = task.terminationStatus
            DispatchQueue.main.async { self.finished(status) }
        }
    }

    private func receive(_ line: String) {
        if line.hasPrefix("@@step ") { phase = String(line.dropFirst(7)) }
        else if line.hasPrefix("@@done ") { donePath = String(line.dropFirst(7)) }
        else if line.hasPrefix("@@fail ") { failure = String(line.dropFirst(7)) }
        else if line.hasPrefix("Log: ") { log = URL(fileURLWithPath: String(line.dropFirst(5))) }
    }

    private func finished(_ status: Int32) {
        running = false; process = nil
        if status == 0, let path = donePath, FileManager.default.fileExists(atPath: path) {
            output = URL(fileURLWithPath: path); phase = "success"
        } else {
            if failure.isEmpty { failure = stopping ? "已停止打包。" : "打包没有完成，请查看日志。" }
            phase = "failure"
        }
        if quitAfterCleanup { NSApp.reply(toApplicationShouldTerminate: true) }
    }

    func confirmQuit() -> NSApplication.TerminateReply {
        guard running else { return .terminateNow }
        if quitAfterCleanup { return .terminateLater }
        let alert = NSAlert()
        alert.messageText = "还在打包，要停下吗？"
        alert.informativeText = "停下后会先收尾。"
        alert.addButton(withTitle: "继续打包")
        alert.addButton(withTitle: "停下")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        // The process may have completed while the alert's nested event loop was open.
        guard running, let process else { return .terminateNow }
        quitAfterCleanup = true; stopping = true
        kill(process.processIdentifier, SIGTERM)
        return .terminateLater
    }

    func reset() { output = nil; failure = ""; phase = "idle"; started = nil }
    func reveal() { if let output { NSWorkspace.shared.activateFileViewerSelecting([output]) } }
    func showLog() {
        if let log { NSWorkspace.shared.open(log) }
        else if let root = Bundle.main.object(forInfoDictionaryKey: "FilmLabProjectPath") as? String {
            NSWorkspace.shared.open(URL(fileURLWithPath: root + "/build/gift", isDirectory: true))
        }
    }
}

@MainActor
final class GiftDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        GiftState.shared.confirmQuit()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if GiftState.shared.running { NSApp.terminate(nil); return false }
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

private struct GiftView: View {
    @ObservedObject var state: GiftState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var nameFocused: Bool
    private let steps = [("prepare", "准备"), ("build", "打包应用"), ("dmg", "做安装盘"), ("restore", "收尾")]
    private let accent = Color(red: 0.97, green: 0.69, blue: 0.40)
    private var motion: Animation { reduceMotion ? .easeOut(duration: 0.18) : .spring(response: 0.48, dampingFraction: 0.82) }
    private var transition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom))
    }

    var body: some View {
        ScrollView { form }
        // One size for every state; unusually long filenames or errors can scroll rather than clip.
        .frame(width: 520, height: 540, alignment: .topLeading)
        .background(Color(red: 0.085, green: 0.09, blue: 0.105))
        .preferredColorScheme(.dark).tint(accent)
        .animation(motion, value: state.phase)
        .animation(motion, value: state.running)
        .onAppear { nameFocused = true; state.autostart() }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 28) {
            HStack(spacing: 12) {
                Image(systemName: "gift.fill").foregroundStyle(accent).font(.system(size: 28))
                Text("做一份礼物").font(.system(size: 30, weight: .semibold))
            }
            if state.phase == "success", let output = state.output {
                VStack(alignment: .leading, spacing: 20) {
                    Text("做好了").font(.system(size: 26, weight: .medium)).foregroundStyle(accent)
                    Text(output.lastPathComponent).font(.system(size: 18)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 12) {
                        Text("存到").foregroundStyle(.secondary)
                        folderDetails(output.deletingLastPathComponent())
                    }
                    primary("在访达中显示", action: state.reveal)
                    Button("再做一个", action: state.reset).buttonStyle(.plain).font(.system(size: 17))
                }.transition(transition)
            } else if state.phase == "failure" {
                VStack(alignment: .leading, spacing: 20) {
                    Text("没做成").font(.system(size: 26, weight: .medium))
                    Text(state.failure).font(.system(size: 18)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    primary("看日志", action: state.showLog)
                    Button("再做一个", action: state.reset).buttonStyle(.plain).font(.system(size: 17))
                }.transition(transition)
            } else if state.running {
                // The form gives way to the steps: both together do not fit the window.
                VStack(alignment: .leading, spacing: 20) {
                    Text("给 \(state.cleanName) 的礼物").font(.system(size: 22, weight: .medium)).lineLimit(1)
                    HStack {
                        Text(state.stopping ? "正在收尾…" : (state.phase == "wait" ? "等别的打包完成…" : "正在制作"))
                        Spacer()
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Text(elapsed(context.date)).monospacedDigit()
                        }
                    }.font(.system(size: 16)).foregroundStyle(.secondary)
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        HStack(spacing: 14) {
                            indicator(index, step.0)
                            Text(step.1).font(.system(size: 19, weight: state.phase == step.0 ? .semibold : .regular))
                                .foregroundStyle(state.phase == step.0 ? Color.white : Color.secondary)
                        }.frame(minHeight: 26)
                    }
                }.transition(transition)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Text("1 · 存到").font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        folderDetails(state.destination)
                        Button("选择…", action: state.chooseDestination)
                            .controlSize(.large).fixedSize()
                    }.padding(.bottom, 12)
                    Text("2 · 朋友的名字").font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary)
                    TextField("名字", text: $state.name)
                        .textFieldStyle(.plain).font(.system(size: 24)).padding(16)
                        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.12)))
                        .focused($nameFocused)
                        .onSubmit { state.start() }
                    primary("生成安装盘", action: state.start).disabled(!state.valid)
                }.transition(transition)
            }
        }
        .padding(36).frame(maxWidth: .infinity, alignment: .leading)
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
            Text(folderName(folder)).font(.system(size: 17, weight: .medium))
            Text((folder.path as NSString).abbreviatingWithTildeInPath)
                .font(.system(size: 13)).foregroundStyle(.secondary)
        }
        .lineLimit(1).truncationMode(.middle)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .help(folder.path)
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 19, weight: .semibold)).frame(maxWidth: .infinity).padding(.vertical, 15)
        }
        .buttonStyle(.plain).foregroundStyle(Color.black)
        .background(accent.opacity((!state.valid || state.running) && title == "生成安装盘" ? 0.35 : 1), in: RoundedRectangle(cornerRadius: 13))
        .keyboardShortcut(.defaultAction)
    }

    @ViewBuilder private func indicator(_ index: Int, _ id: String) -> some View {
        let current = steps.firstIndex { $0.0 == state.phase } ?? -1
        if id == state.phase {
            if reduceMotion {
                Circle().fill(accent).frame(width: 18, height: 18)
            } else {
                ProgressView().controlSize(.small).frame(width: 18, height: 18)
            }
        } else {
            Image(systemName: index < current ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(index < current ? accent : Color.secondary.opacity(0.5)).frame(width: 18, height: 18)
        }
    }

    private func elapsed(_ now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(state.started ?? now)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

@main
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
