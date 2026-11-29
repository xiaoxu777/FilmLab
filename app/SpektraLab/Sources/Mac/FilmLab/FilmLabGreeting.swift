//  FilmLabGreeting.swift — the named gift's windowless first welcome. Nothing here runs without a name.

import SwiftUI
import UIKit
import CoreText

@MainActor
enum FilmLabGreeting {
    static var name: String? {
        let raw = FilmLabCheckArgs.greetingName
            ?? (Bundle.main.object(forInfoDictionaryKey: "FilmLabGreetingName") as? String)
        let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name : nil
    }

    static var style: String {
        let raw = FilmLabCheckArgs.greetingStyle
            ?? (Bundle.main.object(forInfoDictionaryKey: "FilmLabGreetingStyle") as? String)
        return raw == "B" ? "B" : "A"
    }

    static var reachedWelcome = false
    // Also used by a reopened tour, when there is no first-launch run. Register once, shape on demand.
    static let chineseFontName = prepareChineseFont()

    static func welcomeGlyphs(_ title: String) -> [FilmLabGreetingRun.Glyph] {
        typealias Glyph = FilmLabGreetingRun.Glyph
        guard let brand = title.range(of: "FilmLab") else {
            return title.map { Glyph(text: String($0), face: .songti) }
        }
        return title[..<brand.lowerBound].map { Glyph(text: String($0), face: .songti) }
            + "FilmLab".map { Glyph(text: String($0), face: .brand) }
            + title[brand.upperBound...].map { Glyph(text: String($0), face: .songti) }
    }

    static func welcomeLine(_ title: String) -> FilmLabGreetingLine {
        FilmLabGreetingPathCache.line(welcomeGlyphs(title), chineseFontName: chineseFontName)
    }

    static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains {
            (0x2E80...0xA4CF).contains($0.value) || (0xAC00...0xD7FF).contains($0.value)
                || (0xA960...0xA97F).contains($0.value)
                || (0x1100...0x11FF).contains($0.value) || (0xF900...0xFAFF).contains($0.value)
                || (0xFE30...0xFE4F).contains($0.value) || (0xFF00...0xFFEF).contains($0.value)
                || (0x1AFF0...0x1B16F).contains($0.value) || (0x20000...0x323AF).contains($0.value)
        }
    }
    static var shouldShow: Bool {
        !reachedWelcome && !UserDefaults.standard.bool(forKey: FilmLabHome.welcomedKey)
            && (WelcomeCheck.page == nil || WelcomeCheck.page == 0)
    }

    private static func prepareChineseFont() -> String {
        let fallback = "STSongti-SC-Light"
        let bundle = Bundle.main
        let file = bundle.object(forInfoDictionaryKey: "FilmLabGreetingFontFile") as? String
        var bundledName: String?
        if let file {
            if let url = bundle.url(forResource: file, withExtension: nil) {
                var error: Unmanaged<CFError>?
                if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                    fontLog("registered \(file) from bundle")
                } else {
                    let detail = error.map { String(describing: $0.takeRetainedValue()) } ?? "unknown Core Text error"
                    fontLog("could not register \(file): \(detail)")
                }
                bundledName = bundle.object(forInfoDictionaryKey: "FilmLabGreetingFontName") as? String
            } else {
                fontLog("missing bundled font \(file); using Songti SC Light unless overridden")
            }
        }
        let requested = (FilmLabCheckArgs.greetingFont ?? bundledName)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let requested, !requested.isEmpty else { return fallback }
        // Font.custom silently substitutes a system face. UIFont lets us verify the PostScript name
        // after registration (also when Core Text reports an already-registered font on the owner's Mac).
        guard UIFont(name: requested, size: 44) != nil else {
            fontLog("font \(requested) unavailable; using Songti SC Light")
            return fallback
        }
        return requested
    }

    private static func fontLog(_ message: String) {
        FileHandle.standardError.write(Data("FilmLabGreeting: \(message)\n".utf8))
    }

    // One run per process, shared by the root cover and the welcome's drawing gate. A nil name does
    // not even consult the first-launch state, much less construct a window bridge or install a monitor.
    static let run: FilmLabGreetingRun? = {
        guard let name else { return nil }
        guard shouldShow else { return nil }
        return FilmLabGreetingRun(name: name, style: style, chineseFontName: chineseFontName)
    }()
}

@MainActor @Observable
final class FilmLabGreetingRun {
    let name: String
    let style: String
    let chineseFontName: String
    let hello: [Glyph]
    let welcome: [Glyph]
    let helloLine: FilmLabGreetingLine
    let welcomeLine: FilmLabGreetingLine
    let helloWrite: FilmLabGreetingPenSchedule
    let helloErase: FilmLabGreetingPenSchedule
    let welcomeWrite: FilmLabGreetingPenSchedule
    let welcomeTitle: String
    // Line budgets include the stagger. The native window still reads this same clock, including freezes.
    static let helloWriteEnd = 2.0
    static let eraseStart = 2.8
    static let eraseEnd = 3.8
    let arrivalStart = 3.3
    let arrivalEnd = 4.3
    let welcomeWriteEnd = 5.9
    let moveStart = 6.5
    static let end = 7.6
    private(set) var elapsed = 0.0
    private(set) var startedAt: Date?
    private(set) var stopped = false
    var calm = false
    var hasTitleAnchor = false
    // The native bridge installs this only after capturing the ordinary window's exact values.
    @ObservationIgnored var restoreWindow: ((String) -> Void)?
    @ObservationIgnored var didManageOtherApps = false

    struct Glyph: Hashable {
        enum Face: Hashable { case songti, nameA, nameB, brand }
        let text: String
        let face: Face
        var gap = 0.0
    }

    init(name: String, style: String, chineseFontName: String = "STSongti-SC-Light") {
        self.name = name
        self.style = style
        self.chineseFontName = chineseFontName
        // Look up the format, then split at its argument: the comma stays in the prefix, even if the
        // name contains punctuation or happens to be a word in the translation. No new catalog keys.
        let template = L("Hello, %@").replacingOccurrences(of: "%1$@", with: "%@")
        let parts = template.components(separatedBy: "%@")
        let prefix = parts.first ?? ""
        let suffix = parts.dropFirst().joined(separator: "%@")
        var lead = prefix.map { Glyph(text: String($0), face: .songti) }
        if style == "B", !lead.isEmpty { lead[lead.count - 1].gap = 6 }
        hello = lead + name.map { Glyph(text: String($0), face: FilmLabGreeting.isCJK($0) ? .songti : style == "B" ? .nameB : .nameA) }
            + suffix.map { Glyph(text: String($0), face: .songti) }
        welcomeTitle = L("Welcome to FilmLab")
        welcome = FilmLabGreeting.welcomeGlyphs(welcomeTitle)
        helloLine = FilmLabGreetingPathCache.line(hello, chineseFontName: chineseFontName)
        welcomeLine = FilmLabGreetingPathCache.line(welcome, chineseFontName: chineseFontName)
        // Nominal 380/160/150 ms CJK/Latin/punctuation rates are relative pen weights. Normalize
        // each stagger to its whole-line budget, keeping the 55% write / 40% erase overlap exactly.
        helloWrite = FilmLabGreetingPenSchedule(weights: helloLine.glyphs.map(\.penWeight), overlap: 0.55,
                                               duration: Self.helloWriteEnd)
        helloErase = FilmLabGreetingPenSchedule(weights: helloLine.glyphs.map { _ in 0.14 }, overlap: 0.4,
                                               duration: Self.eraseEnd - Self.eraseStart)
        welcomeWrite = FilmLabGreetingPenSchedule(weights: welcomeLine.glyphs.map(\.penWeight), overlap: 0.55,
                                                 duration: welcomeWriteEnd - arrivalEnd)
    }

    var finished: Bool { elapsed >= Self.end }
    var paused: Bool { startedAt == nil || stopped }
    var ground: Double { Self.ease((elapsed - arrivalStart) / (arrivalEnd - arrivalStart)) }
    var moving: Double {
        let t = min(max((elapsed - moveStart) / (Self.end - moveStart), 0), 1)
        // Damped step response with a 1.8% overshoot; a smooth endpoint correction makes both
        // position and velocity exactly settled at t=1. No wall-clock spring state to break stills.
        let response = 1 - exp(-6 * t) * (cos(5 * t) + 1.2 * sin(5 * t))
        let residual = exp(-6.0) * (cos(5.0) + 1.2 * sin(5.0))
        let velocity = 12.2 * exp(-6.0) * sin(5.0)
        return response + residual * Self.ease(t) - velocity * t * t * (t - 1)
    }
    // The title swaps only at the settled endpoint; Reduce Motion fades it in where it belongs.
    var revealing: Double { Self.ease((elapsed - moveStart) / (Self.end - moveStart)) }

    func start() {
        guard startedAt == nil, !finished else { return }
        startedAt = .now
        advance(0)
    }

    func seconds(at date: Date) -> Double {
        if stopped { return elapsed }
        guard let startedAt else { return 0 }
        return min(max(0, date.timeIntervalSince(startedAt)), FilmLabCheckArgs.greetingFreeze ?? Self.end, Self.end)
    }

    func advance(_ seconds: Double) {
        elapsed = seconds
        if elapsed >= min(FilmLabCheckArgs.greetingFreeze ?? Self.end, Self.end) { stopped = true }
        if finished { FilmLabGreeting.reachedWelcome = true }
    }

    func skip() {
        // Restore synchronously, before a key can reach a menu or a click can reach a welcome button.
        restoreWindow?("skip")
        advance(Self.end)
        stopped = true
    }

    static func ease(_ value: Double) -> Double {
        let t = min(max(value, 0), 1)
        return t * t * (3 - 2 * t)
    }
}

/// The only per-frame work is a clamped fraction. Shape construction and stagger normalization happen once.
struct FilmLabGreetingPenSchedule {
    struct Span {
        let start: Double
        let duration: Double
    }
    let spans: [Span]

    init(weights: [Double], overlap: Double, duration: Double) {
        var cursor = 0.0
        var end = 0.0
        var raw: [Span] = []
        for weight in weights {
            raw.append(Span(start: cursor, duration: weight))
            end = max(end, cursor + weight)
            cursor += weight * overlap
        }
        let scale = duration / max(end, 0.001)
        spans = raw.map { Span(start: $0.start * scale, duration: $0.duration * scale) }
    }

    func progress(_ index: Int, at seconds: Double) -> CGFloat {
        let span = spans[index]
        return CGFloat(min(max((seconds - span.start) / span.duration, 0), 1))
    }
}

struct FilmLabGreetingLine {
    struct Glyph {
        let outline: Path
        let sourceIndex: Int
        let penWeight: Double
    }
    let glyphs: [Glyph]
    let size: CGSize
    let baseline: CGFloat
}

@MainActor
private enum FilmLabGreetingPathCache {
    private struct Key: Hashable {
        let source: [FilmLabGreetingRun.Glyph]
        let chineseFontName: String
        let scale: CGFloat
    }
    private static var lines: [Key: FilmLabGreetingLine] = [:]

    static func line(_ source: [FilmLabGreetingRun.Glyph], chineseFontName: String) -> FilmLabGreetingLine {
        let key = Key(source: source, chineseFontName: chineseFontName, scale: MacMetric.scale)
        if let line = lines[key] { return line }
        let attributed = NSMutableAttributedString(string: "")
        var fonts: [FilmLabGreetingRun.Glyph.Face: CTFont] = [:]
        for item in source {
            let ct = fonts[item.face] ?? (font(item.face, chineseFontName: chineseFontName) as CTFont)
            fonts[item.face] = ct
            var attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): ct]
            let tracking = item.face == .brand ? -1.2 : item.face == .songti && chineseFontName == "STSongti-SC-Light" ? 2.0 : 0
            if tracking + item.gap != 0 {
                attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = (tracking + item.gap) / MacMetric.scale
            }
            // Identical adjacent attributes shape as a full run: New York's kerning/ligatures and
            // handwriting joins are retained. No hand-computed per-character positioning.
            attributed.append(NSAttributedString(string: item.text, attributes: attributes))
        }
        let shaped = CTLineCreateWithAttributedString(attributed)
        let text = attributed.string as NSString
        var raw: [(path: CGPath, index: Int, serial: Int, weight: Double)] = []
        var ink = CGRect.null
        for run in CTLineGetGlyphRuns(shaped) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            guard count > 0 else { continue }
            let actualFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] as! CTFont
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
            for i in 0..<count {
                guard let glyph = CTFontCreatePathForGlyph(actualFont, glyphs[i], nil), !glyph.isEmpty else { continue }
                var transform = CTRunGetTextMatrix(run)
                transform.tx += positions[i].x
                transform.ty += positions[i].y
                let positioned = CGMutablePath()
                positioned.addPath(glyph, transform: transform)
                ink = ink.union(positioned.boundingBoxOfPath)
                let index = indices[i]
                let character = index >= 0 && index < text.length
                    ? text.substring(with: text.rangeOfComposedCharacterSequence(at: index)) : ""
                raw.append((positioned, index, raw.count, penWeight(character)))
            }
        }
        // Core Text can split fallback runs or return visual run order. Animate by source reading
        // order, keeping glyphs belonging to one ligature/cluster at their original shaped positions.
        raw.sort { $0.index == $1.index ? $0.serial < $1.serial : $0.index < $1.index }
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let advance = CGFloat(CTLineGetTypographicBounds(shaped, &ascent, &descent, &leading))
        if ink.isNull { ink = .zero }
        let pad = 0.6 / MacMetric.scale
        let left = min(0, ink.minX) - pad
        let top = max(ascent, ink.maxY) + pad
        let bottom = min(-descent - leading, ink.minY) - pad
        // One baseline for the entire attributed line; y-up font outlines become y-down SwiftUI paths.
        // Ink overhangs (italic swashes and descenders) remain inside the cached line's bounds.
        var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -left, ty: top)
        let line = FilmLabGreetingLine(glyphs: raw.map {
            FilmLabGreetingLine.Glyph(outline: Path($0.path.copy(using: &flip)!), sourceIndex: $0.index, penWeight: $0.weight)
        }, size: CGSize(width: max(1, max(advance, ink.maxX) + pad - left), height: max(1, top - bottom)), baseline: top)
        lines[key] = line
        return line
    }

    private static func penWeight(_ character: String) -> Double {
        if character.unicodeScalars.contains(where: { CharacterSet.punctuationCharacters.contains($0) }) { return 0.15 }
        let cjk = character.unicodeScalars.contains {
            (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value)
                || (0xAC00...0xD7AF).contains($0.value) || (0xF900...0xFAFF).contains($0.value)
                || (0x20000...0x323AF).contains($0.value)
        }
        return cjk ? 0.38 : 0.16
    }

    private static func font(_ face: FilmLabGreetingRun.Glyph.Face, chineseFontName: String) -> UIFont {
        switch face {
        case .songti:
            // Preserve the owner's adjustment: handwriting 52 pt; Songti 44 pt.
            let points: CGFloat = chineseFontName == "STSongti-SC-Light" ? 44 : 52
            return UIFont(name: chineseFontName, size: points / MacMetric.scale)
                ?? UIFont(name: "STSongti-SC-Light", size: 44 / MacMetric.scale)
                ?? .systemFont(ofSize: 44 / MacMetric.scale, weight: .light)
        case .nameA:
            let base = UIFont.systemFont(ofSize: 60 / MacMetric.scale, weight: .regular)
            let serif = base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor
            let italic = serif.withSymbolicTraits(serif.symbolicTraits.union(.traitItalic)) ?? serif
            return UIFont(descriptor: italic, size: 60 / MacMetric.scale)
        case .nameB:
            return UIFont(name: "SnellRoundhand", size: 68 / MacMetric.scale)
                ?? .systemFont(ofSize: 68 / MacMetric.scale)
        case .brand:
            let base = UIFont.systemFont(ofSize: 46 / MacMetric.scale, weight: .semibold)
            return UIFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor,
                          size: 46 / MacMetric.scale)
        }
    }
}

/// RootView's sole hook: its background and every shell surface remain mounted but unpainted during
/// the words-only phase. This also preserves the welcome's layout and title anchor for the final move.
struct FilmLabGreetingRoot: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if let run = FilmLabGreeting.run {
            content
                .opacity(run.elapsed >= run.moveStart ? 1 : 0)
                .allowsHitTesting(run.finished)
                .accessibilityHidden(!run.finished)
                .overlayPreferenceValue(FilmLabGreetingTitleKey.self) { anchor in
                    GeometryReader { proxy in
                        let rect = anchor.map { proxy[$0] }.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil }
                        if !run.finished {
                            FilmLabGreetingWelcome(run: run, titleFrame: rect)
                                .interfaceScaled(.macPoints)
                                .onChange(of: rect, initial: true) { _, rect in
                                    run.hasTitleAnchor = (rect?.width ?? 0) > 0
                                }
                        }
                    }
                }
                .background(GreetingWindowBridge(run: run, elapsed: run.elapsed))
                .onChange(of: reduceMotion, initial: true) { _, reduce in
                    run.calm = reduce || CommandLine.arguments.contains("--filmlab-reduce-motion")
                }
        } else {
            content
        }
    }
}

struct FilmLabGreetingTitleKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct FilmLabGreetingTitleProbe: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled {
            content.anchorPreference(key: FilmLabGreetingTitleKey.self, value: .bounds) { $0 }
        } else {
            content
        }
    }
}

struct FilmLabGreetingWelcome: View {
    let run: FilmLabGreetingRun
    let titleFrame: CGRect?
    @Environment(\.interfaceFactor) private var factor

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: run.paused)) { clock in
            GeometryReader { geometry in
                let centre = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
                let sourceScale = min(1, max(1, geometry.size.width - MacMetric.pt(48)) / run.welcomeLine.size.width)
                let source = CGRect(origin: CGPoint(x: centre.x - run.welcomeLine.size.width * sourceScale / 2,
                                                   y: centre.y - run.welcomeLine.size.height * sourceScale / 2),
                                    size: CGSize(width: run.welcomeLine.size.width * sourceScale,
                                                 height: run.welcomeLine.size.height * sourceScale))
                let target = titleFrame.map {
                    CGRect(x: $0.minX / factor, y: $0.minY / factor, width: $0.width / factor, height: $0.height / factor)
                } ?? source
                // The anchor is the drawing's fitted bounds, not the page's full-width title slot.
                // Both trees have the same interfaceScaled factor; divide only the measured window
                // coordinates. No rounding or independent height fit can shift the endpoint's ink.
                let move = run.calm || titleFrame == nil ? 0 : run.moving
                let targetScale = target.width / run.welcomeLine.size.width
                let movingScale = sourceScale + (targetScale - sourceScale) * move
                let position = CGPoint(x: source.midX + (target.midX - source.midX) * move,
                                       y: source.midY + (target.midY - source.midY) * move)
                let groundScale = run.calm ? 1 : 0.985 + 0.015 * run.ground
                ZStack {
                    ZStack {
                        HomeBackdrop()
                        Color.black.opacity(0.18).ignoresSafeArea()
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10 / MacMetric.scale / factor / groundScale,
                                                style: .continuous))
                    .ignoresSafeArea()
                    .scaleEffect(groundScale)
                    .opacity(run.ground * (1 - run.revealing))

                    if run.elapsed < FilmLabGreetingRun.eraseEnd {
                        writtenLine(run.helloLine, writing: run.helloWrite, since: 0,
                                    erasing: run.helloErase, eraseSince: FilmLabGreetingRun.eraseStart)
                            .position(centre)
                    }
                    if run.elapsed >= run.arrivalEnd {
                        writtenLine(run.welcomeLine, writing: run.welcomeWrite, since: run.arrivalEnd, scale: movingScale)
                            .opacity(run.calm || titleFrame == nil ? 1 - run.revealing : 1)
                            .position(position)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { run.skip() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(run.elapsed < run.arrivalEnd ? L("Hello, \(run.name)") : run.welcomeTitle)
            }
            .onChange(of: clock.date, initial: true) { _, date in run.advance(run.seconds(at: date)) }
        }
        .accessibilityIdentifier("filmlab.greeting")
    }

    private func writtenLine(_ line: FilmLabGreetingLine, writing: FilmLabGreetingPenSchedule, since start: Double,
                             erasing: FilmLabGreetingPenSchedule? = nil, eraseSince: Double = .infinity,
                             scale: CGFloat = 1) -> some View {
        let erasingNow = run.elapsed >= eraseSince
        let erased = FilmLabGreetingRun.ease((run.elapsed - eraseSince) / (FilmLabGreetingRun.eraseEnd - FilmLabGreetingRun.eraseStart))
        let appeared = FilmLabGreetingRun.ease((run.elapsed - start) / 0.3)
        return FilmLabGreetingDrawing(line: line, scale: scale, writing: writing, writingTime: run.elapsed - start,
                                      erasing: erasingNow ? erasing : nil, erasingTime: run.elapsed - eraseSince,
                                      calm: run.calm,
                                      halo: (run.calm ? 1 : appeared * (1 - erased)) * (1 - run.revealing))
            .opacity(run.calm ? appeared * (1 - erased) : 1)
    }
}

/// The same ink, pen and shadow at every size, including the welcome after the launch run is gone.
struct FilmLabGreetingDrawing: View {
    let line: FilmLabGreetingLine
    var scale: CGFloat = 1
    var writing: FilmLabGreetingPenSchedule? = nil
    var writingTime = 0.0
    var erasing: FilmLabGreetingPenSchedule? = nil
    var erasingTime = 0.0
    var calm = false
    var halo = 0.0

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(line.glyphs.indices, id: \.self) { index in
                let write = calm ? 1 : writing?.progress(index, at: writingTime) ?? 1
                let erase = calm ? 0 : erasing?.progress(index, at: erasingTime) ?? 0
                if write > 0 && erase < 1 {
                    let glyph = GreetingGlyphOutline(outline: line.glyphs[index].outline)
                    let fill = calm ? 1 : FilmLabGreetingRun.ease(Double((write - 0.6) / 0.4))
                    glyph.fill(Color(hex: 0xECEAE4))
                        .opacity(fill * (1 - FilmLabGreetingRun.ease(Double(erase))))
                    if erasing != nil {
                        glyph.trim(from: erase, to: 1)
                            .stroke(Color(hex: 0xECEAE4), style: Self.pen)
                    } else {
                        glyph.trim(from: 0, to: write)
                            .stroke(Color(hex: 0xECEAE4), style: Self.pen)
                    }
                }
            }
        }
        .frame(width: line.size.width, height: line.size.height)
        .shadow(color: .black.opacity(0.45), radius: MacMetric.pt(8), y: MacMetric.pt(2))
        .background {
            EllipticalGradient(colors: [.black.opacity(0.4), .clear])
                .frame(width: line.size.width * 2, height: line.size.height * 3)
                .blur(radius: MacMetric.pt(12))
                .opacity(halo)
        }
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: line.size.width * scale, height: line.size.height * scale, alignment: .topLeading)
        // A whole-line fade (Reduce Motion) must not show the pen stroke through the fill.
        .compositingGroup()
    }

    private static var pen: StrokeStyle {
        StrokeStyle(lineWidth: 1.2 / MacMetric.scale, lineCap: .round, lineJoin: .round)
    }
}

struct FilmLabGreetingTitle: View {
    let title: String

    var body: some View {
        let line = FilmLabGreeting.welcomeLine(title)
        GeometryReader { geometry in
            // Stay inside the tour column's soft side mask even in the longest translation.
            let scale = min(0.76, max(1, geometry.size.width - MacMetric.pt(24)) / line.size.width)
            FilmLabGreetingDrawing(line: line, scale: scale)
                .anchorPreference(key: FilmLabGreetingTitleKey.self, value: .bounds) { $0 }
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .frame(height: line.size.height * 0.76)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }
}

private struct GreetingGlyphOutline: Shape {
    let outline: Path
    func path(in rect: CGRect) -> Path { outline }
}

/// Finds the real window before starting the clock. Native changes are scoped to this view's window,
/// with symmetric teardown on disappearance; an unsupported bridge stops rather than drawing a fallback.
private struct GreetingWindowBridge: UIViewRepresentable {
    let run: FilmLabGreetingRun
    // An explicit value input makes UIKit update on a frozen/ticking phase even though `run` keeps
    // the same identity. The native state must not depend on SwiftUI retracking reads inside UIView.
    let elapsed: Double
    func makeUIView(context: Context) -> Probe { Probe(run: run) }
    func updateUIView(_ view: Probe, context: Context) { view.update(at: elapsed) }
    static func dismantleUIView(_ view: Probe, coordinator: ()) { view.restore() }

    final class Probe: UIView {
        let run: FilmLabGreetingRun
        private var session: MacWindow.GreetingWindow?
        private var visible: NSObjectProtocol?
        init(run: FilmLabGreetingRun) {
            self.run = run
            super.init(frame: .zero)
            backgroundColor = .clear
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window {
                if visible == nil {
                    visible = NotificationCenter.default.addObserver(forName: UIWindow.didBecomeVisibleNotification,
                                                                     object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.update() }
                    }
                }
                update()
            } else {
                restore()
            }
        }
        override func layoutSubviews() { super.layoutSubviews(); update() }
        func update(at elapsed: Double? = nil) {
            let elapsed = elapsed ?? run.elapsed
            guard elapsed < FilmLabGreetingRun.end else { restore(reason: "finished"); return }
            if session == nil, let window {
                session = MacWindow.GreetingWindow(window: window, probe: self) { [weak run] in run?.skip() }
                // The NSWindow may not yet be ordered in. Wait for the next layout, keeping the clock at 0.
                guard let session else { return }
                run.restoreWindow = { [weak session] reason in session?.restore(reason: reason) }
                // didMoveToWindow/updateUIView can be inside a SwiftUI update. Make the native window
                // clear now, then start the sole clock on the next main turn before its first tick.
                DispatchQueue.main.async { [weak self, weak session] in
                    guard let self, let session, self.session === session else { return }
                    let hideApps = !self.run.didManageOtherApps && !WelcomeCheck.on && !FilmLabCheckArgs.greetingKeepApps
                        && !CommandLine.arguments.contains("--filmlab-greeting-freeze")
                    self.run.didManageOtherApps = true
                    session.beginOpening(hideOtherApps: hideApps)
                    self.run.start()
                }
            }
            session?.apply(ground: run.ground, ordinary: elapsed >= run.arrivalEnd)
        }
        func restore(reason: String = "teardown") {
            session?.restore(reason: reason)
            session = nil
            run.restoreWindow = nil
            if let visible { NotificationCenter.default.removeObserver(visible) }
            visible = nil
        }
    }
}
