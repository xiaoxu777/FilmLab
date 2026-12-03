// Check-only opening cadence and offscreen stills. The timing run never renders a check image.
import SwiftUI
import UIKit
import Darwin

@MainActor enum FilmLabOpeningCheck {
    static func contains(_ flag: String) -> Bool {
        FilmLabCheckCopy.isOne && CommandLine.arguments.contains(flag)
    }

    static func value(_ flag: String) -> String? {
        FilmLabCheckCopy.isOne ? FilmLabCheckArgs.value(flag) : nil
    }
}

// A bare filename gets a private run folder. An absolute path may name a new folder
// directly under the check copy's temp directory. Never adopt an existing folder.
private final class OpeningCheckOutput {
    private let stem: String
    private let directory: Int32

    init(path: String, fileExtension: String) throws {
        let temp = FileManager.default.temporaryDirectory
        let parts = path.components(separatedBy: "/")
        guard FilmLabCheckCopy.isOne, let leaf = parts.last,
              !parts.contains("."), !parts.contains(".."), !path.utf8.contains(0),
              leaf.hasSuffix("." + fileExtension), leaf.count > fileExtension.count + 1 else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        stem = String(leaf.dropLast(fileExtension.count + 1))

        let folderName: String
        if parts.count == 1 {
            folderName = "FilmLabOpening-" + UUID().uuidString
        } else {
            let parent = (path as NSString).deletingLastPathComponent as NSString
            let root = parent.deletingLastPathComponent
            guard path.hasPrefix("/"), !parts.dropFirst().contains(""),
                  root == temp.path || root == temp.resolvingSymlinksInPath().path else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            folderName = parent.lastPathComponent
        }
        let folder = temp.appendingPathComponent(folderName, isDirectory: true)
        guard mkdir(folder.path, 0o700) == 0 else { throw Self.posixError() }
        directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw Self.posixError() }
        FileHandle.standardError.write(Data("Opening check output folder: \(folder.path)\n".utf8))
    }

    deinit { close(directory) }

    // Keep writes relative to the directory we opened. Exclusive creation also refuses
    // a dangling symlink or a file placed at a derived CSV/PNG name between writes.
    func write(_ data: Data, suffix: String) throws {
        let fd = openat(directory, stem + suffix, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.posixError() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: data)
        try file.close()
    }

    private static func posixError() -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
    }
}

@MainActor final class FilmLabOpeningProbe: NSObject {
    static let current: FilmLabOpeningProbe? = {
        guard FilmLabOpeningCheck.contains("--filmlab-opening-probe") else { return nil }
        guard FilmLabOpeningLayout.box, let path = FilmLabOpeningCheck.value("--filmlab-opening-probe") else {
            FileHandle.standardError.write(Data("Opening probe requires a JSON filename and --filmlab-opening-box WxH\n".utf8))
            exit(2)
        }
        do {
            return try FilmLabOpeningProbe(output: OpeningCheckOutput(path: path, fileExtension: "json"))
        } catch {
            FileHandle.standardError.write(Data("Opening probe refused output \(path): \(error)\n".utf8))
            exit(2)
        }
    }()
    private let output: OpeningCheckOutput
    private var link: CADisplayLink?
    private var epoch = 0.0
    private var ticks: [Double] = []
    private struct Change {
        let at: Double
        let phase: String
    }
    private var changes: [Change] = []
    private var foreground = "entry"
    private var background: String?
    private var leaving = false
    private var endPhase: String?
    weak var model: AppServices?
    var normalSize: CGSize?

    private init(output: OpeningCheckOutput) { self.output = output }

    func start() {
        guard link == nil else { return }
        epoch = CACurrentMediaTime()
        ticks.reserveCapacity(2400)
        record()
        let sampler = CADisplayLink(target: self, selector: #selector(tick))
        link = sampler
        sampler.add(to: .main, forMode: .common)
    }

    // Use actual main-thread delivery time. The compositor may keep fading a layer during a gap.
    @objc private func tick() { ticks.append(CACurrentMediaTime()) }

    private func record() {
        let phase = [foreground, background].compactMap { $0 }.joined(separator: "+")
        if changes.last?.phase != phase { changes.append(Change(at: CACurrentMediaTime(), phase: phase)) }
    }

    func mark(_ phase: String) {
        guard link != nil, foreground != phase else { return }
        if phase == "exit-start" { leaving = true }
        foreground = phase
        record()
    }

    func backdrop(_ phase: String?) {
        background = phase
        record()
    }

    func tourEntrance(duration: Double) {
        mark("tour-entrance")
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
            if self?.foreground == "tour-entrance" { self?.mark("tour") }
        }
    }

    func pen(_ run: FilmLabGreetingRun, time: Double) {
        guard run.startedAt != nil, !leaving, endPhase == nil else { return }
        switch time {
        case ..<FilmLabGreetingRun.helloWriteEnd: mark("hello-write")
        case ..<FilmLabGreetingRun.eraseStart: mark("hello-hold")
        case ..<FilmLabGreetingRun.eraseEnd: mark("hello-erase")
        case ..<run.arrivalEnd: mark("between-lines")
        case ..<run.welcomeWriteEnd: mark("welcome-write")
        case ..<run.moveStart: mark("welcome-hold")
        case ..<FilmLabGreetingRun.end: mark("title-handoff")
        default: mark("tour")
        }
    }

    func ended(_ phase: String) {
        guard link != nil, endPhase == nil else { return }
        endPhase = phase
        background = nil
        mark(phase)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.write(reason: "end+1s") }
    }

    private struct Frame: Encodable {
        let tMs: Double
        let gapMs: Double
        let phase: String
    }

    func write(reason: String) {
        guard let link else { return }
        link.invalidate()
        self.link = nil
        // A tick supplies the first endpoint. Never turn the time spent waiting for it into a frame.
        // Account for every phase crossed by a gap, including synchronous work between two ticks.
        var index = 0
        let rows = zip(ticks, ticks.dropFirst()).map { start, end in
            while index + 1 < changes.count && changes[index + 1].at <= start { index += 1 }
            var labels = [changes[index].phase]
            while index + 1 < changes.count && changes[index + 1].at < end {
                index += 1
                labels.append(changes[index].phase)
            }
            return Frame(tMs: (end - epoch) * 1000, gapMs: (end - start) * 1000, phase: labels.joined(separator: ">"))
        }
        let gaps = rows.map(\.gapMs).sorted()
        func percentile(_ p: Double) -> Any {
            guard !gaps.isEmpty else { return NSNull() }
            return gaps[Int(ceil(p * Double(gaps.count))) - 1]
        }
        let slow = rows.filter { $0.gapMs > 34 }
        do {
            var report: [String: Any] = [
                "edition": FilmLabGreeting.name == nil ? "ordinary" : "gift",
                "frames": rows.count, "maxGapMs": gaps.last as Any? ?? NSNull(),
                "over34Count": slow.count,
                "over34List": try JSONSerialization.jsonObject(with: JSONEncoder().encode(slow)),
                "p50": percentile(0.50), "p95": percentile(0.95), "firstFrameExcluded": true,
                "stopReason": reason, "endPhase": endPhase as Any? ?? NSNull(),
                "firstCallbackMs": ticks.first.map { ($0 - epoch) * 1000 } as Any? ?? NSNull(),
                "phaseChanges": changes.map { ["tMs": ($0.at - epoch) * 1000, "phase": $0.phase] }
            ]
            if let size = normalSize { report["normalWindowPt"] = [size.width, size.height] }
            if let store = model?.macLibrary {
                report["catalogAtStop"] = ["sources": store.sources.count, "selected": store.selectedSource?.name as Any? ?? NSNull(),
                                           "status": String(describing: store.selectedSource?.status),
                                           "selectionTotal": store.total, "rowsLoaded": store.loadedImageCount]
            }
            let csv = "tMs,gapMs,phase\n" + rows.map { "\($0.tMs),\($0.gapMs),\($0.phase)\n" }.joined()
            let json = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try output.write(Data(csv.utf8), suffix: ".csv")
            try output.write(json, suffix: ".json")
        } catch { FileHandle.standardError.write(Data("Opening probe write failed: \(error)\n".utf8)) }
    }
}

// UIApplication calls this before connecting a window scene. The snapshot exits here without
// entering the live root or asking AppKit to create, order, activate or capture a window.
extension AppDelegate {
    func application(_ application: UIApplication, willFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if FilmLabOpeningSnapshot.requested {
            do {
                try FilmLabOpeningSnapshot.render()
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("Opening snapshot failed: \(error)\n".utf8))
                exit(1)
            }
        }
        _ = FilmLabOpeningProbe.current
        return true
    }
}

@MainActor enum FilmLabOpeningSnapshot {
    static let requested = FilmLabOpeningCheck.contains("--filmlab-opening-snapshot")

    private static func invalid(_ detail: String) -> NSError {
        NSError(domain: "FilmLabOpeningSnapshot", code: 1, userInfo: [NSLocalizedDescriptionKey: detail])
    }

    static func render() throws {
        guard let path = FilmLabOpeningCheck.value("--filmlab-opening-snapshot"),
              let screen = FilmLabOpeningLayout.fakeScreen else { throw invalid("Specify PNG path and fake screen WxH") }
        Language.shared.start(arguments: CommandLine.arguments)
        let k = MacMetric.scale
        let output = try OpeningCheckOutput(path: path, fileExtension: "png")
        let reference: CGSize
        if let path = FilmLabOpeningCheck.value("--filmlab-opening-reference-probe") {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let report = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            guard let size = report?["normalWindowPt"] as? [Double], size.count == 2,
                  size.allSatisfy({ $0.isFinite && $0 > 0 }) else { throw invalid("Missing measured normalWindowPt") }
            reference = CGSize(width: size[0], height: size[1])
            print("Outline uses measured normal window \(reference) pt, centered for comparison")
        } else {
            reference = MacWindow.OpeningWindow.snapshotReferenceSize(screen: screen)
            print("Outline uses default normal window \(reference) pt, centered for comparison")
        }

        func draw<V: View>(_ scene: String, _ view: V, natural: CGSize, scale: CGFloat, inkScale: CGFloat = 1) throws {
            let size = CGSize(width: natural.width * scale * inkScale, height: natural.height * scale * inkScale)
            let content = ZStack {
                Color(red: 14/255, green: 15/255, blue: 17/255)
                Rectangle().strokeBorder(Color.white.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [7, 5]))
                    .frame(width: reference.width, height: reference.height)
                view.fixedSize()
                    .environment(\.displayScale, k * scale)
                    .scaleEffect(k * scale)
                    .frame(width: size.width, height: size.height)
            }
            .frame(width: screen.width, height: screen.height)
            .clipped()
            .environment(\.interfaceFactor, 1)
            .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 1 // one PNG pixel per AppKit point, on either physical display
            guard let data = renderer.uiImage?.pngData() else { throw invalid("Renderer failed for \(scene)") }
            try output.write(data, suffix: "-\(scene).png")
            print(String(format: "%@ %.2f x %.2f pt; %.2f%% screen width, %.2f%% screen height; scale %.4fx",
                         scene, size.width, size.height, 100 * size.width / screen.width, 100 * size.height / screen.height, scale * inkScale))
        }
        if let name = FilmLabGreeting.name {
            let run = FilmLabGreetingRun(name: name, style: FilmLabGreeting.style, chineseFontName: FilmLabGreeting.chineseFontName)
            for (scene, line) in [("hello", run.helloLine), ("welcome", run.welcomeLine)] {
                let lift = FilmLabOpeningLayout.scaleCeiling(screenWidth: screen.width) / 1.15
                let scale = FilmLabGreetingWelcome.fit(line, real: screen, normal: reference, ceiling: lift, snapshot: true)
                // Keep halo, stroke and blur inside the live drawing's scale transform.
                let view = FilmLabGreetingDrawing(line: line, scale: scale, halo: 1)
                try draw(scene, view, natural: CGSize(width: line.size.width * k, height: line.size.height * k), scale: 1, inkScale: scale)
            }
        } else {
            let model = AppServices(scenario: .empty, persists: false, isSnapshot: true)
            let card = FilmLabWelcome(firstArtCalm: true, immersive: true)
                .appEnvironment(model)
                .environment(\.interfaceFactor, 1)
            let measure = ImageRenderer(content: card)
            var natural = CGSize.zero
            measure.render { size, _ in natural = CGSize(width: size.width * k, height: size.height * k) }
            guard natural.width > 0, natural.height > 0 else { throw invalid("Empty tour layout") }
            let metrics = FilmLabOpeningLayout.metrics(real: screen, natural: natural, normal: reference, screenOverride: screen, report: true)
            try draw("tour", card, natural: natural, scale: metrics.scale)
        }
    }
}
