// One live window-space darkroom. No window snapshot, empty white paper or white flash.
import SwiftUI

@MainActor
struct FilmLabExportCurtain: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(FrameCatalog.self) private var library
    @Environment(AppServices.self) private var model
    private var show: FilmLabExportShow { .shared }
    private var run: MacExportRun { .shared }
    private var calm: Bool { reduceMotion || FilmLabExportFlight.calmCheck }

    var body: some View {
        if FilmLabExportOptions.animation { content }
    }

    private var content: some View {
        GeometryReader { geo in
            // Measure the actual SwiftUI drawing box. UIKit's hosted leaf reported y = -23 despite
            // the visible page being below the bars; keep that probe for comparison, not placement.
            ZStack(alignment: .topLeading) {
                FilmLabExportCurtainCoordinates()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .allowsHitTesting(false).accessibilityHidden(true)
                if show.hasRun && !show.ready && !show.curtainHidden {
                    TimelineView(.animation(minimumInterval: calm ? 1.0 / 15 : 1.0 / 60, paused: show.clockFrozen)) { clock in
                        let t = show.clock(clock.date)
                        FilmLabExportWindowScene(show: show, t: t, window: geo.frame(in: .global), localSize: geo.size, calm: calm)
                            .allowsHitTesting(show.collapsedAt == nil && (show.exitAt.map { t < $0 } ?? true))
                    }
                    // Timeline/Bar local state belongs to this batch, including its high-water mark.
                    .id(show.identity)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .onGeometryChange(for: FilmLabExportCoordinateSpace.self) { reading in
                .init(local: CGRect(origin: .zero, size: reading.size), global: reading.frame(in: .global))
            } action: { space in
                FilmLabExportStage.shared.curtainCoordinates = space
                if CommandLine.arguments.contains("--filmlab-export-rect-log") {
                    let factor = MacMetric.scale * (space.toGlobalScale ?? 1)
                    FileHandle.standardError.write(Data("exportH scale: local=\(space.local.size) global=\(space.global.size) curtainToGlobal=\(space.toGlobalScale ?? 1) catalyst=\(MacMetric.scale) windowPointsPerLocal=\(factor) font13Local=\(13 / factor)\n".utf8))
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(show.hasRun && !show.ready && !show.exiting && show.collapsedAt == nil)
        .onChange(of: run.lines, initial: true) { _, _ in follow() }
        .onChange(of: run.isRunning) { _, _ in follow() }
        .onChange(of: run.stopping) { _, _ in follow() }
        .onChange(of: calm, initial: true) { _, value in show.setCalm(value) }
        .task(id: show.identity) {
            while !Task.isCancelled && !show.idle {
                show.updateEstimate()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    private func follow() {
        show.setCalm(calm)
        show.follow(run) { id in FilmLabExportStage.shared.source(id, library: library, model: model) }
    }
}


/// SwiftUI .global is still in Catalyst scene points. Unlike the page, the curtain has no
/// interfaceScaled modifier: account for both Catalyst's 0.77 and any measured ancestor transform.
/// Fonts and hit targets use exact division, not MacMetric.pt's integer point rounding.
private struct FilmLabExportWindowUnits {
    let toWindow: CGFloat
    func pt(_ points: CGFloat) -> CGFloat { points / toWindow }
    func font(_ points: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: pt(points), weight: weight)
    }
}

/// Horizontal centring belongs to the window. Vertically the entire stage, including unchanged-size
/// text and hit targets, fits between the toolbar and filmstrip. The sheet resizes to fit;
/// the lamp/cone may reduce to 0.8 in a short window, without shrinking the folder or any text.
@MainActor
private struct FilmLabExportLayout {
    var lamp: CGRect
    var paper: CGRect
    var picture: CGRect
    var negative: CGRect
    var folder: CGPoint
    var folderScale: CGFloat
    var count: CGPoint
    var line: CGPoint
    var lineWidth: CGFloat
    var textWidth: CGFloat
    var resultWidth: CGFloat
    var lineHeight: CGFloat
    var instrumentScale: CGFloat
    var endFolder: CGPoint
    var endLine: CGPoint
    var bottom: CGFloat
    static let lampSize = CGSize(width: 180, height: 66)
    static let slotRise: CGFloat = 15

    init(window: CGSize, aspect rawAspect: CGFloat, units: FilmLabExportWindowUnits,
         viewerTop: CGFloat?, viewerBottom: CGFloat?, resultHeight: CGFloat, countWidth: CGFloat, endRatio: CGFloat) {
        let w = max(1, window.width), h = max(1, window.height)
        let aspect = rawAspect.isFinite && rawAspect > 0 ? rawAspect : 1.5
        let margin = units.pt(16)
        let top = max(margin, viewerTop.map { $0 - units.pt(4) } ?? units.pt(56))
        bottom = min(h - margin, viewerBottom.map { $0 - units.pt(8) } ?? h - margin)
        let available = max(1, bottom - top)
        let gap = units.pt(12)
        // Progress needs 67 pt. Reserve the full 84 pt result (summary, reason, Finder) from
        // the start: a failure arriving must not resize the paper or cross the filmstrip.
        lineHeight = max(units.pt(84), resultHeight)
        let lampRoom = available - gap - lineHeight - h * 0.46
        let unit = max(0.8, min(1, (w - 2 * margin) / 520, lampRoom / (Self.lampSize.height + 60)))
        instrumentScale = unit
        let lampW = Self.lampSize.width * unit, lampH = Self.lampSize.height * unit
        let cone: CGFloat = 60 * unit
        folderScale = 1.4 * max(0.05, min(1, (w - 2 * margin) / 520, (bottom - margin) / 360))
        let fw = FilmLabExportFolder.size.width * folderScale
        let fh = FilmLabExportFolder.size.height * folderScale
        let sideGap = units.pt(28)
        let occupied = max(fw * 1.15, countWidth)
        // A 4%-of-width margin, preserving the source rect's finished/film-canvas aspect.
        let ratio = aspect / (0.92 + 0.08 * aspect)
        let maxW = max(1, w - 2 * (margin + sideGap + fw / 2 + occupied / 2))
        let maxH = max(1, available - lampH - cone - gap - lineHeight)
        let paperH = min(h * 0.46, maxH, maxW / ratio)
        let paperW = paperH * ratio
        let blockH = lampH + cone + paperH + gap + lineHeight
        let y0 = top + max(0, (available - blockH) / 2)
        let rect = CGRect(x: (w - paperW) / 2, y: y0 + lampH + cone, width: paperW, height: paperH)
        paper = rect
        picture = rect.insetBy(dx: paperW * 0.04, dy: paperW * 0.04)
        lamp = CGRect(x: (w - lampW) / 2, y: y0, width: lampW, height: lampH)
        let negH = min(42 * unit, cone - 8 * unit), negW = min(108 * unit, negH * aspect)
        let fitH = negW / aspect
        negative = CGRect(x: (w - negW) / 2, y: lamp.maxY - 6 * unit, width: negW, height: fitH)
        folder = CGPoint(x: rect.maxX + sideGap + fw / 2, y: rect.maxY - fh / 2)
        count = CGPoint(x: folder.x, y: rect.maxY + units.pt(20))
        lineWidth = paperW
        textWidth = min(w - 2 * margin, max(paperW, units.pt(360)))
        resultWidth = min(w - 2 * margin, max(paperW, units.pt(480)))
        line = CGPoint(x: w / 2, y: rect.maxY + gap + lineHeight / 2)
        // Prefer the existing centred folder; move the whole result up only if its fixed-size
        // name line / Finder button needs the room. Summary, reason and button never shrink.
        let endH = fh * endRatio
        let endBlockH = endH + gap + lineHeight
        let preferred = h / 2 - units.pt(24) - endH / 2
        let endTop = max(top, min(preferred, bottom - endBlockH))
        endFolder = CGPoint(x: w / 2, y: endTop + endH / 2)
        endLine = CGPoint(x: w / 2, y: endTop + endH + gap + lineHeight / 2)
    }
}

@MainActor
private struct FilmLabExportWindowScene: View {
    let show: FilmLabExportShow
    let t: Double
    let window: CGRect
    let localSize: CGSize
    let calm: Bool
    typealias Beat = FilmLabExportBeat

    private var exit: Double { show.exitAt ?? .infinity }
    private var collapse: Double { show.collapsedAt.map { phase($0, $0 + 0.24) } ?? 0 }
    private var dim: Double { ease(phase(0, 0.3)) * (1 - phase(exit, exit + Beat.dimOut)) * (1 - collapse) }
    private var stageFade: Double { ease(phase(0, 0.3)) * (1 - phase(exit, exit + Beat.dimOut)) * (1 - collapse) }
    private var endBegan: Double { show.endAt ?? .infinity }
    private var gathered: Double { calm ? 0 : ease(phase(endBegan, endBegan + Beat.gather)) }
    private var apparatusFade: Double {
        // A calm single files and ends in the same turn. Keep its photo through the hold so its
        // 0.3 s cross-fade can actually complete; the entire calm stage fades with the dim.
        calm && show.landed > 0 ? 1 : 1 - phase(endBegan, endBegan + Beat.gather)
    }
    private var stopFade: Double { show.stopAt.map { 1 - phase($0, $0 + 0.3) } ?? 1 }
    private var check: Double {
        guard let at = show.checkAt, !show.stopped, show.problems.isEmpty else { return 0 }
        if calm { return phase(at, at + 0.3) }
        let u = t - at
        return u <= 0 ? 0 : 1 - exp(-9 * u) * cos(13 * u)
    }
    private var bump: Double { calm ? 1 : 1 + 0.05 * show.bumps.reduce(0) { $0 + WelcomeMotion.pop(t - $1) } }
    private var grow: CGFloat { calm ? 1 : CGFloat(1 + 0.30 * gathered) }
    private var folderLight: Double {
        let start = show.checkAt ?? show.endAt ?? .infinity
        return ease(phase(start, start + 0.3))
    }
    private var folderBrightness: Double { -0.12 * (1 - folderLight) }
    private var curtainScale: CGFloat {
        let measured = FilmLabExportStage.shared.curtainCoordinates?.toGlobalScale ?? 1
        return measured.isFinite && measured > 0 ? measured : 1
    }
    private var units: FilmLabExportWindowUnits { .init(toWindow: MacMetric.scale * curtainScale) }
    private var canReveal: Bool { show.folder != nil && show.landed > 0 && !show.demo }
    private var resultHeight: CGFloat {
        units.pt(22 + (show.problems.isEmpty ? 0 : 24) + (canReveal ? 38 : 0))
    }
    private var viewerRect: CGRect? {
        let stage = FilmLabExportStage.shared
        guard stage.viewer.width > 1, stage.viewer.height > 1,
              let page = stage.pageCoordinates, stage.current == page.frameID,
              let global = page.space.toGlobal(stage.viewer),
              let local = stage.swiftUICurtainRect(global), local.minY.isFinite, local.maxY.isFinite else { return nil }
        return local
    }
    private var tray: CGPoint {
        let stage = FilmLabExportStage.shared, r = stage.trayGlobal
        if r.width > 0 {
            if let local = stage.swiftUICurtainRect(r) { return CGPoint(x: local.midX, y: local.midY) }
            return CGPoint(x: (r.midX - window.minX) / curtainScale, y: (r.midY - window.minY) / curtainScale)
        }
        return CGPoint(x: units.pt(36), y: max(units.pt(20), localSize.height - units.pt(66)))
    }
    var body: some View {
        // A conservative tabular-digit width keeps even large batch counts inside the window.
        let countWidth = units.pt(CGFloat(String(show.landed).count + String(show.total).count + 3) * 16)
        let viewer = viewerRect
        let l = FilmLabExportLayout(window: localSize, aspect: show.paperAspect, units: units,
                                    viewerTop: viewer?.minY, viewerBottom: viewer?.maxY, resultHeight: resultHeight,
                                    countWidth: countWidth, endRatio: calm ? 1 : 1.3)
        ZStack(alignment: .topLeading) {
            // Dim the live window uniformly. Neither a Metal snapshot nor an opaque picture-sized
            // patch belongs here: both produced the rectangular black hole in the owner's B1 capture.
            Color.black.opacity(0.88 * dim)
                .overlay {
                    RadialGradient(colors: [.clear, .black.opacity(0.12 * dim)], center: .center,
                                   startRadius: localSize.height * 0.15, endRadius: max(localSize.width, localSize.height) * 0.72)
                }
                .overlay {
                    RadialGradient(colors: [FilmLabExportMaterials.slot.opacity(0.08 * dim), .clear],
                                   center: .topLeading, startRadius: 0, endRadius: max(localSize.width, localSize.height) * 0.85)
                        .allowsHitTesting(false)
                }
                .overlay { FilmLabExportGrain(opacity: 0.025 * dim, blend: .screen).allowsHitTesting(false) }
                .overlay {
                    // 0.88 + (1 - 0.88) / 3 = 0.92 over the stage, softly back to the edge dim.
                    RadialGradient(stops: [.init(color: .black.opacity(dim / 3), location: 0),
                                           .init(color: .black.opacity(dim / 3), location: 0.55),
                                           .init(color: .clear, location: 1)],
                                   center: .center, startRadius: 0, endRadius: max(localSize.width, localSize.height) * 0.62)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                // While it works the dim takes the clicks; during the end's hold a click lifts it at once.
                .onTapGesture { if !show.running { show.dismissEnd() } }
                .allowsHitTesting(show.running || t < exit)
            stage(l)
                .scaleEffect(calm ? 1 : 1 - 0.14 * collapse, anchor: .center)
                .offset(x: calm ? 0 : (tray.x - l.paper.midX) * 0.24 * collapse,
                        y: calm ? 0 : (tray.y - l.paper.midY) * 0.24 * collapse)
                .opacity(stageFade)
                .allowsHitTesting(false).accessibilityHidden(true)
            if !calm, show.stopAt == nil, let source = show.opening, source.exposure, t < Beat.lift + 0.02, collapse == 0 { lift(source, l) }
            line(l)
                .frame(width: ended ? l.resultWidth : l.textWidth, height: l.lineHeight, alignment: .top)
                .position(linePosition(l))
                .opacity(stageFade)
            if !calm, show.landed > 0, show.abortAt == nil, t >= exit, collapse == 0 { exitingFolder(l) }
        }
        .frame(width: localSize.width, height: localSize.height, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filmlab.export.curtain")
        .transaction { $0.animation = nil }
    }

    // MARK: the stage

    private func stage(_ l: FilmLabExportLayout) -> some View {
        ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                FilmLabExportPaper()
                    .frame(width: l.paper.width, height: l.paper.height).position(x: l.paper.midX, y: l.paper.midY)
                if calm, show.active == nil { calmPrints(l) } else if let p = show.active { print(p, l) }
                if !calm, let p = show.active {
                    projection(p, l)
                    FilmLabExportProjectionCone(amount: projectionAmount(p), top: 108 * l.instrumentScale, time: t)
                        .frame(width: l.paper.width, height: l.paper.minY - l.lamp.maxY + FilmLabExportLayout.slotRise * l.instrumentScale)
                        .position(x: l.paper.midX, y: (l.lamp.maxY - FilmLabExportLayout.slotRise * l.instrumentScale + l.paper.minY) / 2)
                    negative(p, l)
                }
                FilmLabExportLamp(on: calm ? stopFade : (show.active.map { projectionAmount($0) } ?? 0),
                                  source: calm ? nil : show.active?.source, number: (show.activeID ?? 0) + 1,
                                  windowOn: calm ? 0 : (show.active.map { projectionAmount($0) } ?? 0))
                    .scaleEffect(l.instrumentScale).position(x: l.lamp.midX, y: l.lamp.midY)
            }
            .frame(width: localSize.width, height: localSize.height, alignment: .topLeading)
            .opacity(apparatusFade)
            if (show.landed > 0 || !ended), calm || t < exit { folder(l) }
        }
        .frame(width: localSize.width, height: localSize.height, alignment: .topLeading)
    }

    /// Projection is held, then extinguished. Failed-before-projection never lights the lamp.
    private func projectionAmount(_ p: FilmLabExportShow.Photo) -> Double {
        guard !calm, let start = p.projection,
              p.failed.map({ $0 > start }) ?? true else { return 0 }
        let end = start + p.projectionDuration * p.k
        let failureFade = p.failed.map { 1 - phase($0, $0 + Beat.coneOut) } ?? 1
        return ease(phase(start, start + 0.04 * p.k)) * (1 - phase(end, end + Beat.coneOut * p.k)) * stopFade * failureFade
    }

    private func projection(_ p: FilmLabExportShow.Photo, _ l: FilmLabExportLayout) -> some View {
        face(p.source, number: p.id + 1, box: l.picture.size, negative: 1)
            .blur(radius: 1.5)
            .mask {
                RadialGradient(stops: [.init(color: .white, location: 0),
                                       .init(color: .white.opacity(0.8), location: 0.45),
                                       .init(color: .clear, location: 1)],
                               center: .center, startRadius: 0, endRadius: max(l.picture.width, l.picture.height) * 0.7)
            }
            .opacity(0.78 * projectionAmount(p))
            .frame(width: l.picture.width, height: l.picture.height)
            .position(x: l.picture.midX, y: l.picture.midY)
    }

    /// Shadows first on dark stock, then the saved photograph in full colour. The margin stays dark.
    private func print(_ p: FilmLabExportShow.Photo, _ l: FilmLabExportLayout) -> some View {
        let imageTime = min(t, show.stopAt ?? t)
        let d = FilmLabExportDevelop.amount(at: imageTime, projection: p.projection, duration: p.projectionDuration, saved: p.saved, off: p.off, tempo: p.k)
        let failed = p.failed.map { t >= $0 } ?? false
        return ZStack {
            developing(p, in: l.picture.size, amount: d)
                .saturation(failed ? 0 : 1)
            if failed {
                Color.gray.opacity(0.5)
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.danger).font(.system(size: 22))
            }
        }
        .frame(width: l.picture.width, height: l.picture.height)
        .position(x: l.picture.midX, y: l.picture.midY)
        .opacity(show.stopAt.map { 1 - phase($0, $0 + 0.3) } ?? 1)
    }

    private func developing(_ p: FilmLabExportShow.Photo, in box: CGSize, amount d: Double) -> some View {
        ZStack {
            face(p.source, number: p.id + 1, box: box)
                .saturation(0.25).contrast(1.65).brightness(-0.24)
                .colorMultiply(FilmLabExportMaterials.pale)
                .opacity(ease(phase01(d, 0, 0.35)))
            face(p.source, number: p.id + 1, box: box)
                .saturation(0.45).contrast(0.7).colorMultiply(FilmLabExportMaterials.pale)
                .opacity(WelcomeMotion.ease(.inOut, phase01(d, 0.18, 0.65)))
            face(p.source, number: p.id + 1, box: box)
                .opacity(WelcomeMotion.ease(.inOut, phase01(d, 0.4, 1)))
        }
    }

    /// Feed the strip up through the capsule's bottom slot. The lamp is drawn over it, so the
    /// swallowed part cannot float over the housing; projection then lights the glass on its face.
    private func negative(_ p: FilmLabExportShow.Photo, _ l: FilmLabExportLayout) -> some View {
        let a = p.exposure ?? .infinity, f = p.projection ?? .infinity, k = p.k
        let first = a == 0
        let appear = first ? (t >= Beat.lift ? 1.0 : 0.0) : ease(phase(a, a + Beat.laterNegative * 0.35 * k))
        let feed = ease(phase(f - Beat.negative * k, f))
        let slotY = l.lamp.maxY - FilmLabExportLayout.slotRise * l.instrumentScale
        let y = WelcomeMotion.lerp(l.negative.midY, slotY, feed)
        return face(p.source, number: p.id + 1, box: l.negative.size, negative: 1)
            .background(FilmLabExportMaterials.negativeBase)
            .clipShape(RoundedRectangle(cornerRadius: 1.5))
            .scaleEffect(1 - 0.35 * feed)
            .opacity(appear * (t < f ? 1 : 0) * stopFade
                     * (p.failed.map { t >= $0 ? 0 : 1 } ?? 1))
            .position(x: l.negative.midX, y: y)
            .mask(alignment: .topLeading) {
                Rectangle().frame(width: localSize.width, height: max(0, localSize.height - slotY))
                    .offset(y: slotY)
            }
    }

    /// The folder, its back behind the prints in the air and its front over them.
    private func folder(_ l: FilmLabExportLayout) -> some View {
        let s = l.folderScale * CGFloat(bump) * grow
        let centre = folderPosition(l)
        return ZStack(alignment: .topLeading) {
            FilmLabExportFolder(count: show.landed, batch: show.total > 1, layer: .back)
                .brightness(folderBrightness)
                .scaleEffect(s).position(centre)
            if !calm { ForEach(show.flying) { p in filing(p, l) } }
            FilmLabExportFolder(count: show.landed, batch: show.total > 1, check: check, calm: calm, layer: .front)
                .brightness(folderBrightness)
                .scaleEffect(s).position(centre)
            count.position(l.count).opacity(calm ? 1 : 1 - gathered)
        }
    }

    private var count: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(String(show.landed)).foregroundStyle(Theme.text)
            Text(" / \(show.total)").foregroundStyle(Theme.dim)
        }
        .font(units.font(22, .semibold)).monospacedDigit().fixedSize()
    }

    /// The sheet underneath remains dark. Room light reaches only the lifted print's narrow border;
    /// the gloss passes once and the last part of the flight settles behind the folder's front.
    private func filing(_ p: FilmLabExportShow.Photo, _ l: FilmLabExportLayout) -> some View {
        let start = p.flight ?? .infinity
        let u = phase(start, start + Beat.file * p.k)
        let e = WelcomeMotion.ease(.inOut, u), wave = sin(.pi * e)
        let endW = FilmLabExportFolder.size.width * l.folderScale * 0.7
        // Fit both dimensions: a narrow portrait must not grow tall to fill the folder's width.
        let scale = min(1, endW / max(l.paper.width, 1),
                        FilmLabExportFolder.size.height * l.folderScale * 0.65 / max(l.paper.height, 1))
        let endY = l.folder.y + 12 * l.folderScale
        let tuck = sin(phase01(u, 0.72, 1) * .pi * 2) * (1 - u) * 9
        return ZStack {
            FilmLabExportPaper(white: phase01(u, 0, 0.18), shadow: 1 + wave)
            face(p.source, number: p.id + 1, box: l.picture.size)
        }
        .frame(width: l.paper.width, height: l.paper.height)
        .overlay {
            GeometryReader { geo in
                LinearGradient(colors: [.clear, .white.opacity(0.24), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: geo.size.width * 0.42, height: geo.size.height * 2)
                    .rotationEffect(.degrees(18))
                    .offset(x: geo.size.width * (-0.6 + 2.1 * u), y: -geo.size.height / 2)
                    .opacity(sin(.pi * u))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .shadow(color: .black.opacity(0.45 * wave), radius: 12, y: 7)
        .scaleEffect(WelcomeMotion.lerp(1, scale, e))
        .rotationEffect(.degrees(-2.5 * wave))
        .position(x: WelcomeMotion.lerp(l.paper.midX, l.folder.x, e),
                  y: WelcomeMotion.lerp(l.paper.midY, endY, e) - l.paper.height * 0.16 * wave + tuck)
    }

    /// Reduce Motion: the paper shows the last photo filed, the newest cross-fading over the one before.
    private func calmPrints(_ l: FilmLabExportLayout) -> some View {
        ZStack {
            ForEach(show.calmShown, id: \.self) { id in
                if let p = show.photo(id) {
                    face(p.source, number: id + 1, box: l.picture.size)
                        .opacity(id == show.calmShown.last ? (p.landed.map { phase($0, $0 + 0.3) } ?? 1) : 1)
                }
            }
        }
        .frame(width: l.picture.width, height: l.picture.height)
        .position(x: l.picture.midX, y: l.picture.midY)
        .opacity(show.stopAt.map { 1 - phase($0, $0 + 0.3) } ?? 1)
    }

    private func face(_ source: FilmLabExportShow.Source?, number: Int, box: CGSize, negative: Double = 0) -> some View {
        let original = source?.size ?? CGSize(width: 184, height: 106)
        let s = min(box.width / max(original.width, 1), box.height / max(original.height, 1))
        return FilmLabExportPrintFace(source: source, number: number, negative: negative)
            .scaleEffect(s).frame(width: box.width, height: box.height).clipped()
    }

    /// Scale leads position: the lifted copy is capped below the sheet size from its very first frame.
    /// Rise first, then move into the negative slot, keeping its top below the lamp's bottom edge.
    private func lift(_ source: FilmLabExportShow.Source, _ l: FilmLabExportLayout) -> some View {
        let start = source.globalRect.flatMap { FilmLabExportStage.shared.swiftUICurtainRect($0) }
        let rect = start ?? .zero
        let fit = min(l.picture.width * 0.7 / max(source.size.width, 1),
                      l.picture.height * 0.7 / max(source.size.height, 1), 1)
        let endFit = min(l.negative.width / max(source.size.width, 1), l.negative.height / max(source.size.height, 1))
        let shrink = ease(phase(0, Beat.lift * 0.55))
        let scale = WelcomeMotion.lerp(fit, min(fit, endFit), shrink)
        let width = source.size.width * scale, height = source.size.height * scale
        let x0 = min(max(rect.midX, units.pt(16) + width / 2), localSize.width - units.pt(16) - width / 2)
        let y0 = min(max(rect.midY, l.paper.minY + height / 2), l.bottom - height / 2)
        let x = WelcomeMotion.lerp(x0, l.negative.midX, ease(phase(Beat.lift * 0.45, Beat.lift)))
        let y = max(l.lamp.maxY - 6 * l.instrumentScale + height / 2,
                    WelcomeMotion.lerp(y0, l.negative.midY, ease(phase(Beat.lift * 0.12, Beat.lift))))
        return FilmLabExportPrintFace(source: source, negative: phase(Beat.lift * 0.25, Beat.lift))
            .scaleEffect(scale).position(x: x, y: y)
            .opacity(start == nil ? 0 : 1)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func folderPosition(_ l: FilmLabExportLayout) -> CGPoint {
        CGPoint(x: WelcomeMotion.lerp(l.folder.x, l.endFolder.x, gathered),
                y: WelcomeMotion.lerp(l.folder.y, l.endFolder.y, gathered))
    }

    private func linePosition(_ l: FilmLabExportLayout) -> CGPoint {
        if calm { return l.line }
        let end = show.landed == 0
            ? CGPoint(x: localSize.width / 2, y: min(l.bottom - l.lineHeight / 2, localSize.height / 2)) : l.endLine
        return CGPoint(x: WelcomeMotion.lerp(l.line.x, end.x, gathered),
                       y: WelcomeMotion.lerp(l.line.y, end.y, gathered))
    }

    private func exitingFolder(_ l: FilmLabExportLayout) -> some View {
        // The dim fades completely before the folder arrives; it keeps its starting point during the fade.
        let e = WelcomeMotion.ease(.inOut, phase(exit + Beat.dimOut, exit + Beat.dimOut + Beat.home))
        let start = folderPosition(l)
        let global = FilmLabExportStage.shared.trayGlobal
        let endScale = global.width > 0 ? global.width / curtainScale / FilmLabExportFolder.size.width : 0.25
        return FilmLabExportFolder(count: show.landed, batch: show.total > 1, check: check)
            .brightness(folderBrightness)
            .scaleEffect(WelcomeMotion.lerp(l.folderScale * grow, endScale, e))
            .position(x: WelcomeMotion.lerp(start.x, tray.x, e),
                      y: WelcomeMotion.lerp(start.y, tray.y, e) - 40 * sin(.pi * e))
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    // MARK: the line under the paper

    private var ended: Bool { show.endAt.map { t >= $0 } ?? false }

    @ViewBuilder private func line(_ l: FilmLabExportLayout) -> some View {
        if ended {
            VStack(spacing: units.pt(8)) {
                Text(endText).font(units.font(16, .semibold)).monospacedDigit()
                    .foregroundStyle(Theme.text).lineLimit(1).frame(height: units.pt(22))
                    .accessibilityIdentifier("filmlab.export.estimate")
                if !show.problems.isEmpty {
                    Text(problemText).font(units.font(12)).foregroundStyle(Theme.danger)
                        .lineLimit(1).truncationMode(.middle).help(problemText)
                        .frame(maxWidth: .infinity).frame(height: units.pt(16))
                }
                if canReveal, let folder = show.folder {
                    Button { UIApplication.shared.open(folder) } label: { Text(L("Show in Finder")) }
                        .buttonStyle(FilmLabExportRevealButton(units: units))
                        .fixedSize().padding(.top, units.pt(2))
                        .accessibilityIdentifier("filmlab.export.curtain.reveal")
                }
            }
        } else {
            VStack(spacing: units.pt(8)) {
                Text(progressText).font(units.font(show.stopped ? 16 : 13, show.stopped ? .semibold : .medium))
                    .monospacedDigit().foregroundStyle(Theme.text).lineLimit(1)
                    .frame(height: units.pt(20))
                    .accessibilityIdentifier("filmlab.export.estimate")
                FilmLabExportBar(value: bar, calm: calm, frozen: show.clockFrozen, height: units.pt(3))
                    .frame(width: l.lineWidth)
                HStack(spacing: units.pt(22)) {
                    quiet(L("Stop")) {
                        show.requestStop()
                        if show.demo { FilmLabExportCheck.stop() } else { MacExportRun.shared.stop() }
                    }
                    .disabled(show.stopped || !show.running).accessibilityIdentifier("filmlab.export.curtain.stop")
                    quiet(L("Collapse")) { show.collapse() }.accessibilityIdentifier("filmlab.export.collapse")
                }
                .frame(height: units.pt(28))
            }
        }
    }

    private func quiet(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(units.font(13, .medium))
                .padding(.horizontal, units.pt(6)).frame(minHeight: units.pt(28)).contentShape(Rectangle())
        }
        .buttonStyle(FilmLabExportQuietButton())
    }

    private var bar: Double {
        if show.total > 1 {
            let n = Double(max(show.total, 1)), filed = Double(show.landed)
            return show.landed >= show.total ? 1 : max(filed / n, min(show.fraction, (filed + 0.9) / n))
        }
        if show.landed >= 1 { return 1 }
        let p = show.active ?? show.flying.first
        let d = p.map { FilmLabExportDevelop.amount(at: t, projection: $0.projection, duration: $0.projectionDuration, saved: $0.saved, off: $0.off, tempo: $0.k) } ?? 0
        return 0.04 + 0.9 * max(calm ? show.fraction : 0, d)
    }

    private var progressText: String {
        if show.stopped { return L("Stopped") }
        if show.total == 1 { return L("Exporting print…") }
        let count = L("Exporting") + " \(show.landed) / \(show.total)"
        // A time left only while files are still being made.
        guard show.landed < show.total, show.completed < show.total,
              let seconds = show.estimate.seconds, seconds > 0 else { return count }
        let (n, unit) = FilmLabExportProgress.rounded(seconds)
        switch unit {
        case .seconds: return count + Fmt.dot + L("About \(n) seconds")
        case .minutes: return count + Fmt.dot + L("About \(n) minutes")
        case .hours: return count + Fmt.dot + L("About \(n) hours")
        }
    }

    private var endText: String {
        FilmLabExportResult.text(saved: show.landed, problems: show.problems.count, stopped: show.stopped)
    }

    private var problemText: String {
        show.problems.map { $0.name + Fmt.dot + L(shown: $0.problem ?? "") }.joined(separator: Fmt.dot)
    }

    private func phase(_ a: Double, _ b: Double) -> Double {
        guard a.isFinite, b.isFinite else { return 0 }
        return WelcomeMotion.phase(t, a, b)
    }
    private func phase01(_ x: Double, _ a: Double, _ b: Double) -> Double { WelcomeMotion.phase(x, a, b) }
    private func ease(_ t: Double) -> Double { WelcomeMotion.ease(.out, t) }
}

/// Window-point Finder button, below the summary and (when present) the problem name.
private struct FilmLabExportRevealButton: ButtonStyle {
    let units: FilmLabExportWindowUnits
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(units.font(13, .medium))
            .foregroundStyle(FilmLabExportMaterials.slot)
            .padding(.horizontal, units.pt(12)).frame(minHeight: units.pt(28))
            .background {
                Capsule().fill(LinearGradient(colors: [Color(hex: 0x2B251E), Color(hex: 0x171410)],
                                               startPoint: .top, endPoint: .bottom))
            }
            .overlay { Capsule().strokeBorder(FilmLabExportMaterials.slot.opacity(hover ? 0.5 : 0.25), lineWidth: units.pt(0.75)) }
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .onHover { hover = $0 }
    }
}

/// 停止 / 收起: text only, quiet, a little brighter under the pointer.
private struct FilmLabExportQuietButton: ButtonStyle {
    var accent = false
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(accent ? Theme.accent : (hover ? Theme.text : Theme.secondaryText))
            .opacity(configuration.isPressed ? 0.6 : 1)
            .onHover { hover = $0 }
    }
}

/// The thin amber bar under the line. It never runs backwards.
private struct FilmLabExportBar: View {
    let value: Double
    let calm: Bool
    let frozen: Bool
    let height: CGFloat
    @State private var highWater: Double
    init(value: Double, calm: Bool, frozen: Bool, height: CGFloat) {
        self.value = value; self.calm = calm; self.frozen = frozen; self.height = height
        _highWater = State(initialValue: min(1, max(0, value)))
    }
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.15))
                Capsule().fill(Theme.accent).frame(width: max(0, geo.size.width * highWater))
            }
            .animation(frozen ? nil : calm ? .linear(duration: 0.15) : .spring(response: 0.5, dampingFraction: 1), value: highWater)
        }
        .frame(height: height)
        .onChange(of: value, initial: true) { _, value in highWater = max(highWater, min(1, max(0, value))) }
        .onChange(of: frozen) { _, _ in highWater = max(highWater, min(1, max(0, value))) }
        .accessibilityElement().accessibilityLabel(L("Export"))
        .accessibilityValue(Text(highWater, format: .percent.precision(.fractionLength(0))))
    }
}
