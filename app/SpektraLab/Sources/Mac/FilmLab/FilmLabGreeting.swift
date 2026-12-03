//  FilmLabGreeting.swift — the named gift's pen clock and title hand-over, inside FilmLabOpening.

import SwiftUI
import UIKit
import CoreText

@MainActor
enum FilmLabGreeting {
    static let name: String? = {
        let raw = (FilmLabCheckCopy.isOne ? FilmLabCheckArgs.greetingName : nil)
            ?? FilmLabKeptGreeting.value("FilmLabGreetingName")
        let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return name?.isEmpty == false ? name : nil
    }()

    static let style: String = {
        let raw = (FilmLabCheckCopy.isOne ? FilmLabCheckArgs.greetingStyle : nil)
            ?? FilmLabKeptGreeting.value("FilmLabGreetingStyle")
        return raw == "B" ? "B" : "A"
    }()

    private static let fontOverride = FilmLabCheckCopy.isOne ? FilmLabCheckArgs.greetingFont : nil
    static var reachedWelcome = false
    // Also used by a reopened tour, when there is no first-launch run. Register once, shape on demand.
    private static var registeredFont: String?
    static var chineseFontName: String {
        if let registeredFont { return registeredFont }
        let name = prepareChineseFont(override: fontOverride)
        registeredFont = name
        return name
    }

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
        !reachedWelcome && (WelcomeCheck.on || !UserDefaults.standard.bool(forKey: FilmLabHome.welcomedKey))
            && (WelcomeCheck.page == nil || WelcomeCheck.page == 0)
    }

    nonisolated private static func prepareChineseFont(override: String?) -> String {
        let fallback = "STSongti-SC-Light"
        let file = FilmLabKeptGreeting.value("FilmLabGreetingFontFile")
        var bundledName: String?
        if let file {
            if let url = FilmLabKeptGreeting.fontURL(file) {
                var error: Unmanaged<CFError>?
                if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) {
                    fontLog("registered \(file) from bundle")
                } else {
                    let detail = error.map { String(describing: $0.takeRetainedValue()) } ?? "unknown Core Text error"
                    fontLog("could not register \(file): \(detail)")
                }
                bundledName = FilmLabKeptGreeting.value("FilmLabGreetingFontName")
            } else {
                fontLog("missing bundled font \(file); using Songti SC Light unless overridden")
            }
        }
        let requested = (override ?? bundledName)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let requested, !requested.isEmpty else { return fallback }
        // Font.custom silently substitutes a system face. UIFont lets us verify the PostScript name
        // after registration (also when Core Text reports an already-registered font on the owner's Mac).
        guard UIFont(name: requested, size: 44) != nil else {
            fontLog("font \(requested) unavailable; using Songti SC Light")
            return fallback
        }
        return requested
    }

    nonisolated private static func fontLog(_ message: String) {
        FileHandle.standardError.write(Data("FilmLabGreeting: \(message)\n".utf8))
    }

    static var run: FilmLabGreetingRun?

    // Capture language and Catalyst units on their owner. Font registration, Core Text shaping
    // and shadow masks can take hundreds of milliseconds on the first use of the gift font.
    static func prepareRun(name: String) async -> FilmLabGreetingRun {
        let override = fontOverride
        let existing = registeredFont
        let fontName = await Task.detached(priority: .userInitiated) {
            existing ?? prepareChineseFont(override: override)
        }.value
        registeredFont = fontName
        let hello = FilmLabGreetingRun.helloGlyphs(name: name, style: style)
        let welcome = welcomeGlyphs(L("Welcome to FilmLab"))
        await FilmLabGreetingPathCache.warm([hello, welcome], chineseFontName: fontName)
        return FilmLabGreetingRun(name: name, style: style, chineseFontName: fontName)
    }
}

@MainActor @Observable
final class FilmLabGreetingRun {
    let name: String
    let style: String
    let chineseFontName: String
    let hello: [Glyph]
    let welcome: [Glyph]
    let helloTitle: String
    let helloLine: FilmLabGreetingLine
    let welcomeLine: FilmLabGreetingLine
    let helloWrite: FilmLabGreetingPenSchedule
    let helloErase: FilmLabGreetingPenSchedule
    let welcomeWrite: FilmLabGreetingPenSchedule
    let welcomeTitle: String
    // Line budgets include the stagger. Keep the checked pen/title clock, including freezes.
    static let helloWriteEnd = 2.0
    static let eraseStart = 2.8
    static let eraseEnd = 3.8
    let arrivalStart = 3.3
    let arrivalEnd = 4.3
    let welcomeWriteEnd = 5.9
    let moveStart = 6.5
    static let end = 7.6
    @ObservationIgnored private(set) var elapsed = 0.0
    private(set) var startedAt: Date?
    private(set) var stopped = false
    var calm = false
    var hasTitleAnchor = false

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
        hello = Self.helloGlyphs(name: name, style: style)
        helloTitle = hello.map(\.text).joined()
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

    static func helloGlyphs(name: String, style: String) -> [Glyph] {
        // Look up the format, then split at its argument: the comma stays in the prefix, even if the
        // name contains punctuation or happens to be a word in the translation. No new catalog keys.
        let template = L("Hello, %@").replacingOccurrences(of: "%1$@", with: "%@")
        let parts = template.components(separatedBy: "%@")
        let prefix = parts.first ?? ""
        let suffix = parts.dropFirst().joined(separator: "%@")
        var lead = prefix.map { Glyph(text: String($0), face: .songti) }
        if style == "B", !lead.isEmpty { lead[lead.count - 1].gap = 6 }
        return lead + name.map { Glyph(text: String($0), face: FilmLabGreeting.isCJK($0) ? .songti : style == "B" ? .nameB : .nameA) }
            + suffix.map { Glyph(text: String($0), face: .songti) }
    }

    private(set) var finished = false
    private(set) var handingOff = false
    private static let freeze = FilmLabCheckCopy.isOne ? FilmLabCheckArgs.greetingFreeze : nil
    var paused: Bool { startedAt == nil || stopped }
    var ground: Double { Self.ease((elapsed - arrivalStart) / (arrivalEnd - arrivalStart)) }
    func moving(at elapsed: Double) -> Double {
        let t = min(max((elapsed - moveStart) / (Self.end - moveStart), 0), 1)
        // Damped step response with a 1.8% overshoot; a smooth endpoint correction makes both
        // position and velocity exactly settled at t=1. No wall-clock spring state to break stills.
        let response = 1 - exp(-6 * t) * (cos(5 * t) + 1.2 * sin(5 * t))
        let residual = exp(-6.0) * (cos(5.0) + 1.2 * sin(5.0))
        let velocity = 12.2 * exp(-6.0) * sin(5.0)
        return response + residual * Self.ease(t) - velocity * t * t * (t - 1)
    }
    // The title swaps only at the settled endpoint; Reduce Motion fades it in where it belongs.
    private(set) var revealing = 0.0

    func start() {
        guard startedAt == nil, !finished else { return }
        startedAt = .now
        advance(0)
    }

    func seconds(at date: Date) -> Double {
        if stopped { return elapsed }
        guard let startedAt else { return 0 }
        return min(max(0, date.timeIntervalSince(startedAt)), Self.freeze ?? Self.end, Self.end)
    }

    func advance(_ seconds: Double) {
        FilmLabOpeningProbe.current?.pen(self, time: seconds)
        elapsed = seconds
        if !handingOff && seconds >= moveStart { handingOff = true }
        if !finished && seconds >= Self.end { finished = true }
        if handingOff {
            let fade = Self.ease((seconds - moveStart) / (Self.end - moveStart))
            if fade != revealing { revealing = fade }
        }
        if elapsed >= min(Self.freeze ?? Self.end, Self.end) { stopped = true }
        if finished { FilmLabGreeting.reachedWelcome = true }
    }

    func skip() {
        // Only end the words. The opening keeps the same window through the whole tour.
        advance(Self.end)
        stopped = true
    }

    static func ease(_ value: Double) -> Double {
        let t = min(max(value, 0), 1)
        return t * t * (3 - 2 * t)
    }
}

/// Shape construction and stagger normalization happen once. Each pen tick reads the cached spans.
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
        let bounds: CGRect
        let sourceIndex: Int
        let penWeight: Double
    }
    let glyphs: [Glyph]
    let size: CGSize
    let baseline: CGFloat
    let shadow: CGImage?
    let shadowBounds: CGRect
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
        let line = shape(source, chineseFontName: chineseFontName, scale: key.scale)
        lines[key] = line
        return line
    }

    static func warm(_ sources: [[FilmLabGreetingRun.Glyph]], chineseFontName: String) async {
        let scale = MacMetric.scale
        for source in sources {
            let key = Key(source: source, chineseFontName: chineseFontName, scale: scale)
            guard lines[key] == nil else { continue }
            lines[key] = await Task.detached(priority: .userInitiated) {
                shape(source, chineseFontName: chineseFontName, scale: scale)
            }.value
        }
    }

    nonisolated private static func shape(_ source: [FilmLabGreetingRun.Glyph], chineseFontName: String,
                                          scale: CGFloat) -> FilmLabGreetingLine {
        let attributed = NSMutableAttributedString(string: "")
        var fonts: [FilmLabGreetingRun.Glyph.Face: CTFont] = [:]
        for item in source {
            let ct = fonts[item.face] ?? (font(item.face, chineseFontName: chineseFontName, scale: scale) as CTFont)
            fonts[item.face] = ct
            var attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): ct]
            let tracking = item.face == .brand ? -1.2 : item.face == .songti && chineseFontName == "STSongti-SC-Light" ? 2.0 : 0
            if tracking + item.gap != 0 {
                attributes[NSAttributedString.Key(kCTKernAttributeName as String)] = (tracking + item.gap) / scale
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
        let pad = 0.6 / scale
        let left = min(0, ink.minX) - pad
        let top = max(ascent, ink.maxY) + pad
        let bottom = min(-descent - leading, ink.minY) - pad
        // One baseline for the entire attributed line; y-up font outlines become y-down SwiftUI paths.
        // Ink overhangs (italic swashes and descenders) remain inside the cached line's bounds.
        var flip = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -left, ty: top)
        let glyphs = raw.map {
            let path = Path($0.path.copy(using: &flip)!)
            return FilmLabGreetingLine.Glyph(outline: path, bounds: path.boundingRect, sourceIndex: $0.index, penWeight: $0.weight)
        }
        let size = CGSize(width: max(1, max(advance, ink.maxX) + pad - left), height: max(1, top - bottom))
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -18 / scale, dy: -18 / scale)
        // Only the pen varies. Bake the soft shadow once, at bounded resolution even for long names.
        let format = UIGraphicsImageRendererFormat()
        format.scale = min(2, 2048 / bounds.width, 512 / bounds.height)
        let silhouette = CGMutablePath()
        for glyph in glyphs { silhouette.addPath(glyph.outline.cgPath) }
        let shadow = UIGraphicsImageRenderer(size: bounds.size, format: format).image { image in
            let context = image.cgContext
            context.translateBy(x: -bounds.minX, y: -bounds.minY)
            context.setShadow(offset: CGSize(width: 0, height: 2 / scale), blur: 8 / scale,
                              color: UIColor.black.withAlphaComponent(0.45).cgColor)
            context.addPath(silhouette)
            context.fillPath()
            context.setShadow(offset: .zero, blur: 0, color: nil)
            context.setBlendMode(.clear)
            context.addPath(silhouette)
            context.fillPath()
        }
        return FilmLabGreetingLine(glyphs: glyphs, size: size, baseline: top, shadow: shadow.cgImage, shadowBounds: bounds)
    }

    nonisolated private static func penWeight(_ character: String) -> Double {
        if character.unicodeScalars.contains(where: { CharacterSet.punctuationCharacters.contains($0) }) { return 0.15 }
        let cjk = character.unicodeScalars.contains {
            (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value)
                || (0xAC00...0xD7AF).contains($0.value) || (0xF900...0xFAFF).contains($0.value)
                || (0x20000...0x323AF).contains($0.value)
        }
        return cjk ? 0.38 : 0.16
    }

    nonisolated private static func font(_ face: FilmLabGreetingRun.Glyph.Face, chineseFontName: String, scale: CGFloat) -> UIFont {
        switch face {
        case .songti:
            // Preserve the owner's adjustment: handwriting 52 pt; Songti 44 pt.
            let points: CGFloat = chineseFontName == "STSongti-SC-Light" ? 44 : 52
            return UIFont(name: chineseFontName, size: points / scale)
                ?? UIFont(name: "STSongti-SC-Light", size: 44 / scale)
                ?? .systemFont(ofSize: 44 / scale, weight: .light)
        case .nameA:
            let base = UIFont.systemFont(ofSize: 60 / scale, weight: .regular)
            let serif = base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor
            let italic = serif.withSymbolicTraits(serif.symbolicTraits.union(.traitItalic)) ?? serif
            return UIFont(descriptor: italic, size: 60 / scale)
        case .nameB:
            return UIFont(name: "SnellRoundhand", size: 68 / scale)
                ?? .systemFont(ofSize: 68 / scale)
        case .brand:
            let base = UIFont.systemFont(ofSize: 46 / scale, weight: .semibold)
            return UIFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor,
                          size: 46 / scale)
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

    static func fit(_ line: FilmLabGreetingLine, real: CGSize, normal: CGSize?, ceiling: CGFloat = 1, snapshot: Bool = false) -> CGFloat {
        let natural = CGSize(width: line.size.width * MacMetric.scale, height: line.size.height * MacMetric.scale)
        return min(ceiling, FilmLabOpeningLayout.metrics(real: real, natural: natural, normal: normal,
                                                   screenOverride: snapshot ? real : nil, report: snapshot).scale)
    }

    var body: some View {
        GeometryReader { geometry in
            let centre = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let real = CGSize(width: geometry.size.width * MacMetric.scale, height: geometry.size.height * MacMetric.scale)
            let normal = FilmLabOpening.shared.normalSize
            let ceiling = FilmLabOpeningLayout.scaleCeiling(screenWidth: FilmLabOpeningLayout.fakeScreen?.width ?? real.width)
            let lift = ceiling / 1.15      // 1 on laptops; the owner's larger size on a big screen
            let helloScale = Self.fit(run.helloLine, real: real, normal: normal, ceiling: lift)
            let maximum = Self.fit(run.welcomeLine, real: real, normal: normal, ceiling: ceiling)
            let sourceScale = min(lift, maximum)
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
            let targetScale = min(maximum, target.width / run.welcomeLine.size.width)
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: run.paused)) { clock in
                let elapsed = run.seconds(at: clock.date)
                let move = run.calm || titleFrame == nil ? 0 : run.moving(at: elapsed)
                let movingScale = sourceScale + (targetScale - sourceScale) * min(1, max(0, move))
                let position = CGPoint(x: source.midX + (target.midX - source.midX) * move,
                                       y: source.midY + (target.midY - source.midY) * move)
                ZStack {
                    if elapsed < FilmLabGreetingRun.eraseEnd {
                        writtenLine(run.helloLine, elapsed: elapsed, writing: run.helloWrite, since: 0,
                                    erasing: run.helloErase, eraseSince: FilmLabGreetingRun.eraseStart,
                                    scale: helloScale)
                            .position(centre)
                    }
                    if elapsed >= run.arrivalEnd {
                        writtenLine(run.welcomeLine, elapsed: elapsed, writing: run.welcomeWrite, since: run.arrivalEnd, scale: movingScale)
                            .opacity(run.calm || titleFrame == nil ? 1 - run.revealing : 1)
                            .position(position)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { run.skip() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(elapsed < run.arrivalEnd ? run.helloTitle : run.welcomeTitle)
                .onChange(of: clock.date, initial: true) { _, date in run.advance(run.seconds(at: date)) }
            }
            .onChange(of: real, initial: true) { _, _ in
                guard FilmLabOpeningLayout.reportRequested else { return }
                for (name, line, scale) in [("hello", run.helloLine, helloScale), ("welcome", run.welcomeLine, sourceScale)] {
                    let size = CGSize(width: line.size.width * MacMetric.scale * scale,
                                      height: line.size.height * MacMetric.scale * scale)
                    FilmLabOpening.shared.log("layout-report greeting=\(name) surface=\(real) screen=\(FilmLabOpeningLayout.fakeScreen ?? real) normal=\(String(describing: normal)) ink=\(size) AppKit pt; scale=\(scale)")
                }
            }
        }
        .accessibilityIdentifier("filmlab.greeting")
    }

    private func writtenLine(_ line: FilmLabGreetingLine, elapsed: Double, writing: FilmLabGreetingPenSchedule, since start: Double,
                             erasing: FilmLabGreetingPenSchedule? = nil, eraseSince: Double = .infinity,
                             scale: CGFloat = 1) -> some View {
        let erasingNow = elapsed >= eraseSince
        let erased = FilmLabGreetingRun.ease((elapsed - eraseSince) / (FilmLabGreetingRun.eraseEnd - FilmLabGreetingRun.eraseStart))
        let appeared = FilmLabGreetingRun.ease((elapsed - start) / 0.3)
        return FilmLabGreetingDrawing(line: line, scale: scale, writing: writing, writingTime: elapsed - start,
                                      erasing: erasingNow ? erasing : nil, erasingTime: elapsed - eraseSince,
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
        Canvas { context, _ in
            let bounds = line.shadowBounds
            context.translateBy(x: -bounds.minX, y: -bounds.minY)
            let ink = GraphicsContext.Shading.color(Color(hex: 0xECEAE4))
            if let shadow = line.shadow {
                var shadowContext = context
                if !calm && (writing != nil || erasing != nil) {
                    // Reveal only the part reached by the pen. All glyphs share one cached blur.
                    var mask = Path()
                    for (i, glyph) in line.glyphs.enumerated() {
                        let write = writing?.progress(i, at: writingTime) ?? 1
                        let erase = erasing?.progress(i, at: erasingTime) ?? 0
                        guard write > erase else { continue }
                        var band = glyph.bounds.insetBy(dx: bounds.minX, dy: bounds.minY)
                        let width = band.width
                        band.origin.x += width * erase
                        band.size.width = width * (write - erase)
                        mask.addRect(band)
                    }
                    shadowContext.clip(to: mask)
                }
                shadowContext.draw(Image(decorative: shadow, scale: 1), in: bounds)
            }
            for (i, glyph) in line.glyphs.enumerated() {
                let write = calm ? 1 : writing?.progress(i, at: writingTime) ?? 1
                let erase = calm ? 0 : erasing?.progress(i, at: erasingTime) ?? 0
                guard write > 0, erase < 1 else { continue }
                var fill = context
                fill.opacity = FilmLabGreetingRun.ease(Double((write - 0.6) / 0.4)) * (1 - FilmLabGreetingRun.ease(Double(erase)))
                fill.fill(glyph.outline, with: ink)
                let stroke = write == 1 && erase == 0 ? glyph.outline : glyph.outline.trimmedPath(from: erase, to: write)
                context.stroke(stroke, with: ink, style: Self.pen)
            }
        }
        .frame(width: line.shadowBounds.width, height: line.shadowBounds.height)
        .frame(width: line.size.width, height: line.size.height)
        .background {
            // A fixed soft mask can stretch with any line. Only its opacity is animated.
            Image(decorative: Self.haloMask, scale: 1).resizable()
                .frame(width: line.size.width * 2, height: line.size.height * 3)
                .opacity(halo)
        }
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: line.size.width * scale, height: line.size.height * scale, alignment: .topLeading)
        // A whole-line fade (Reduce Motion) must not show the pen stroke through the fill.
        .compositingGroup()
    }

    private static let haloMask: CGImage = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 192, height: 192), format: format).image { image in
            let colors = [UIColor.black.withAlphaComponent(0.4).cgColor, UIColor.clear.cgColor] as CFArray
            guard let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors,
                                            locations: [0, 1]) else { return }
            let center = CGPoint(x: 96, y: 96)
            image.cgContext.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                               endCenter: center, endRadius: 96, options: [])
        }.cgImage!
    }()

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
