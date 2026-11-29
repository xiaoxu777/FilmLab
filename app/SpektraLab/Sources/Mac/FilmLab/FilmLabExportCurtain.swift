// One window-space host. The old page overlay only records geometry and sources; it draws nothing.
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
                        FilmLabExportWindowScene(show: show, t: t, window: geo.frame(in: .global), calm: calm)
                            .allowsHitTesting(show.collapsedAt == nil && (show.exitAt.map { t < $0 + 0.4 } ?? true))
                    }
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .onGeometryChange(for: FilmLabExportCoordinateSpace.self) { reading in
                .init(local: CGRect(origin: .zero, size: reading.size), global: reading.frame(in: .global))
            } action: { FilmLabExportStage.shared.curtainCoordinates = $0 }
        }
        .ignoresSafeArea()
        .allowsHitTesting(show.hasRun && !show.ready && show.collapsedAt == nil)
        .onChange(of: run.lines, initial: true) { _, _ in follow() }
        .onChange(of: run.isRunning) { _, _ in follow() }
        .onChange(of: run.stopping) { _, _ in follow() }
        .onChange(of: calm, initial: true) { _, value in show.calm = value }
        .task(id: show.identity) {
            FilmLabExportMaterials.prepare()
            while !Task.isCancelled && !show.idle {
                show.updateEstimate()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    private func follow() {
        show.calm = calm
        show.follow(run) { id in FilmLabExportStage.shared.source(id, library: library, model: model) }
    }
}

@MainActor
private struct FilmLabExportWindowScene: View {
    let show: FilmLabExportShow
    let t: Double
    let window: CGRect
    let calm: Bool
    private var scale: CGFloat { max(0.1, min(window.height * 0.59 / 340, window.width * 0.84 / 460)) }
    private var progressWidth: CGFloat { min(window.width - MacMetric.pt(32), MacMetric.pt(396)) }
    private var progressHeight: CGFloat { MacMetric.pt(96) }
    private var origin: CGPoint {
        CGPoint(x: window.width / 2 - 230 * scale,
                y: max(MacMetric.pt(12), (window.height - 340 * scale - progressHeight - MacMetric.pt(12)) / 2))
    }
    private var exit: Double { show.exitAt ?? .infinity }
    private var collapse: Double { show.collapsedAt.map { phase($0, $0 + 0.24) } ?? 0 }
    private var dim: Double { ease(phase(0, 0.35)) * (1 - phase(exit, exit + 0.4)) * (1 - collapse) }
    private var machineFade: Double { ease(phase(0, 0.35)) * (1 - phase(exit, exit + 0.4)) * (1 - collapse) }
    private var rise: CGFloat {
        calm ? 0 : CGFloat(16 * exp(-9 * max(0, t)) * (cos(12 * max(0, t)) + 0.75 * sin(12 * max(0, t))))
    }
    private var photo: FilmLabExportShow.Photo? { show.active }
    private var lamp: Double {
        let exposing = photo.flatMap { p in p.flash.map { t >= $0 } == true ? p : nil }
        guard !calm, let p = exposing ?? show.previous, let flash = p.flash else { return 0 }
        let off = min(p.off ?? .infinity, show.stopAt ?? .infinity, p.failed ?? .infinity)
        return ease(phase(flash, flash + 0.12 * p.k)) * (1 - phase(off, off + 0.08 * p.k))
    }
    private var check: Double { show.checkAt.map { ease(phase($0, $0 + 0.18)) } ?? 0 }
    private var bump: Double { calm ? 1 : 1 + 0.035 * show.bumps.reduce(0) { $0 + WelcomeMotion.pop(t - $1) } }
    private var tray: CGPoint {
        let r = FilmLabExportStage.shared.trayGlobal
        return r.width > 0 ? CGPoint(x: r.midX - window.minX, y: r.midY - window.minY)
                          : CGPoint(x: 36, y: max(20, window.height - 66))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Dim the live window uniformly. Neither a Metal snapshot nor an opaque picture-sized
            // patch belongs here: both produced the rectangular black hole in the owner's B1 capture.
            Color.black.opacity(0.72 * dim)
                .overlay {
                    RadialGradient(colors: [.clear, .black.opacity(0.08 * dim)], center: .center,
                                   startRadius: window.height * 0.12, endRadius: max(window.width, window.height) * 0.72)
                }
                .contentShape(Rectangle()).onTapGesture { }
            machine
                .scaleEffect(scale * (calm ? 1 : 1 - 0.14 * collapse), anchor: .topLeading)
                .offset(x: origin.x + (calm ? 0 : (tray.x - origin.x) * 0.24 * collapse),
                        y: origin.y + rise * scale + (calm ? 0 : (tray.y - origin.y) * 0.24 * collapse))
                .opacity(machineFade).allowsHitTesting(false).accessibilityHidden(true)
            if !calm, let source = show.opening, source.exposure, t < 0.4, collapse == 0 { flyIn(source) }
            progress
                .frame(width: progressWidth, height: progressHeight)
                .position(x: window.width / 2, y: origin.y + 340 * scale + MacMetric.pt(12) + progressHeight / 2)
                .opacity(machineFade)
            if !calm, show.landed > 0, show.abortAt == nil, t >= exit, collapse == 0 { exitingFolder }
        }
        .frame(width: window.width, height: window.height, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filmlab.export.curtain")
        .transaction { $0.animation = nil }
    }

    private var machine: some View {
        ZStack(alignment: .topLeading) {
            FilmLabExportEnlargerBody().equatable()
            // Small red glass is the only bright point on the lamp house; its glow follows the lamp.
            Capsule().fill(Color(hex: 0xC94528).opacity(0.18 + 0.72 * lamp))
                .frame(width: 11, height: 3).shadow(color: Color(hex: 0xE75630).opacity(lamp * 0.55), radius: 3)
                .position(x: 220, y: 41)
            negatives
            FilmLabExportCarrierFront().equatable().offset(x: 106, y: 75)
            FilmLabExportLightCone().fill(LinearGradient(colors: [Color(hex: 0xFFE1AD).opacity(0.12 * lamp),
                                                                              Color(hex: 0xFFE1AD).opacity(0.028 * lamp)],
                                                       startPoint: .top, endPoint: .bottom))
                .frame(width: 198, height: 40).position(x: 180, y: 183)
                .blendMode(.plusLighter)
            easel
            if show.landed == 0 || t < exit {
                FilmLabExportFolder(count: show.landed, batch: show.total > 1, layer: .back)
                    .scaleEffect(bump).position(x: 378, y: 272)
                if !calm, let p = show.flying { filing(p) }
                FilmLabExportFolder(count: show.landed, batch: show.total > 1, check: check, layer: .front)
                    .scaleEffect(bump).position(x: 378, y: 272)
            }
        }
        .frame(width: 460, height: 340, alignment: .topLeading)
    }

    private var negatives: some View {
        let p = photo ?? show.previous
        let start = p?.exposure ?? 0
        let first = start == 0
        let advance = calm || first ? 1 : WelcomeMotion.ease(.inOut, phase(start, start + 0.3 * (p?.k ?? 1)))
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(Color(hex: 0x30291F)).frame(width: 178, height: 38)
            ForEach(0..<15, id: \.self) { i in
                let x = (CGFloat(i) * 12 + CGFloat(104 * advance)).truncatingRemainder(dividingBy: 178)
                Rectangle().fill(Color(hex: 0x11110F)).frame(width: 3, height: 3).offset(x: x, y: 2)
                Rectangle().fill(Color(hex: 0x11110F)).frame(width: 3, height: 3).offset(x: x, y: 33)
            }
            if let p {
                if calm || !(first && show.opening?.exposure == true && t < 0.4) {
                    negative(p).position(x: 89 - CGFloat(104 * (1 - advance)), y: 19)
                }
                if show.total > 1 {
                    if let previous = show.previous, previous.id != p.id {
                        negative(previous).position(x: 89 + CGFloat(104 * advance), y: 19)
                    }
                    if let next = show.photo(p.id + 1) {
                        negative(next).position(x: -15 - CGFloat(104 * (1 - advance)), y: 19)
                    }
                }
            }
        }
        .frame(width: 178, height: 38, alignment: .topLeading)
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                    .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
        .opacity(calm ? 1 : ease(phase(0.2, 0.4)))
        .offset(x: 91, y: 80)
    }

    private func negative(_ p: FilmLabExportShow.Photo) -> some View {
        face(p, box: CGSize(width: 96, height: 28), negative: 1)
            .background(Color(hex: 0x342A20))
    }

    private var easel: some View {
        let p = photo
        let scan = p.map(sweep) ?? (calm ? 1 : 0)
        let failed = p?.failed.map { t >= $0 } ?? false
        return ZStack {
            Rectangle().fill(Color(hex: 0xB0AA92))
            ZStack(alignment: .top) {
                Rectangle().fill(LinearGradient(colors: [Color(hex: 0xE4DFD1), Color(hex: 0xD8D3C5)],
                                                startPoint: .topLeading, endPoint: .bottomTrailing))
                if let p {
                    face(p, box: CGSize(width: 184, height: 106))
                        .brightness(calm ? 0 : 0.10 * (1 - scan))
                        .mask(alignment: .top) { Rectangle().frame(height: calm ? 106 : 106 * scan).blur(radius: calm ? 0 : 1.5) }
                        .padding(.top, 8)
                    if !calm, lamp > 0 {
                        LinearGradient(colors: [Color(hex: 0xFFDDA5).opacity(0.055 * lamp), .clear],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                            .blendMode(.plusLighter)
                        Rectangle().fill(LinearGradient(colors: [.clear, Color(hex: 0xFFE0A0).opacity(0.36), .clear],
                                                        startPoint: .top, endPoint: .bottom))
                            .frame(height: 13).offset(y: 106 * scan + 2)
                            .opacity(lamp * (0.8 + 0.2 * sin(max(0, t - (p.flash ?? t)) * 2)))
                            .blendMode(.plusLighter)
                    }
                    if failed {
                        Color.gray.opacity(0.45)
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(Theme.danger).font(.system(size: 14))
                            .offset(x: 84, y: -3)
                    }
                }
            }
            // Same 200 × 122 matte sheet and 8-point image inset as the filing print: no size jump at lift.
            .frame(width: 200, height: 122).clipped()
            .shadow(color: .black.opacity(0.3), radius: 0.8, x: 0.6, y: 1)
            // Blade top faces are narrow and sharp. Dark sides and a tiny offset shadow give them depth.
            VStack(spacing: 0) {
                blade(vertical: false).frame(height: 5)
                Spacer(minLength: 0)
                blade(vertical: false).frame(height: 5)
            }
            HStack(spacing: 0) {
                blade(vertical: true).frame(width: 5)
                Spacer(minLength: 0)
                blade(vertical: true).frame(width: 5)
            }
        }
        .frame(width: 204, height: 122)
        .shadow(color: .black.opacity(0.35), radius: 2, x: 1, y: 2.5)
        .position(x: 180, y: 257)
    }
    private func blade(vertical: Bool) -> some View {
        Rectangle().fill(LinearGradient(colors: [Color(hex: 0xCDD0C3), Color(hex: 0x7F877C), Color(hex: 0x373F36)],
                                        startPoint: vertical ? .leading : .top, endPoint: vertical ? .trailing : .bottom))
            .overlay(alignment: vertical ? .leading : .top) {
                Rectangle().fill(Color(hex: 0xF3F0D9).opacity(0.65))
                    .frame(width: vertical ? 0.45 : nil, height: vertical ? nil : 0.45)
            }
            .shadow(color: .black.opacity(0.45), radius: 0.5, x: 0.6, y: 0.8)
    }
    private func sweep(_ p: FilmLabExportShow.Photo) -> Double {
        FilmLabExportScan.sweep(at: t, flash: p.flash, saved: p.saved, tempo: p.k, calm: calm)
    }

    private func face(_ p: FilmLabExportShow.Photo, box: CGSize, negative: Double = 0) -> some View {
        let original = p.source?.size ?? CGSize(width: 184, height: 106)
        let s = min(box.width / max(original.width, 1), box.height / max(original.height, 1))
        return FilmLabExportPrintFace(source: p.source, number: p.id + 1, negative: negative)
            .scaleEffect(s).frame(width: box.width, height: box.height)
    }

    private func filing(_ p: FilmLabExportShow.Photo) -> some View {
        let start = p.flight ?? .infinity
        let e = WelcomeMotion.ease(.inOut, phase(start, start + 0.34 * p.k)), wave = sin(.pi * e)
        return face(p, box: CGSize(width: 184, height: 106))
            .padding(8).background(Color(hex: 0xECE6D9))
            .scaleEffect(WelcomeMotion.lerp(1, 96.0 / 200, e))
            .rotationEffect(.degrees(-6 * wave))
            .shadow(color: .black.opacity(0.3 * wave), radius: 4, y: 4 * wave)
            .position(x: WelcomeMotion.lerp(180, 378, e), y: WelcomeMotion.lerp(257, 302, e) - 30 * wave)
    }

    private func flyIn(_ source: FilmLabExportShow.Source) -> some View {
        let start = source.globalRect.flatMap { FilmLabExportStage.shared.swiftUICurtainRect($0) }
        let rect = start ?? .zero
        let s = min(96 * scale / max(source.size.width, 1), 28 * scale / max(source.size.height, 1))
        let targetSize = CGSize(width: source.size.width * s, height: source.size.height * s)
        let target = CGRect(x: origin.x + 180 * scale - targetSize.width / 2,
                            y: origin.y + (99 + rise) * scale - targetSize.height / 2,
                            width: targetSize.width, height: targetSize.height)
        let moving = FilmLabExportGeometry.flight(from: rect, to: target, phase: phase(0, 0.4), lift: 24 * scale)
        return FilmLabExportPrintFace(source: source, negative: phase(0.2, 0.4))
            .scaleEffect(x: moving.width / max(source.size.width, 1), y: moving.height / max(source.size.height, 1))
            .position(x: moving.midX, y: moving.midY)
            .opacity(start == nil ? 0 : 1)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var exitingFolder: some View {
        // Fade the dim completely before arrival; keep the same starting point during the fade.
        let e = WelcomeMotion.ease(.inOut, phase(exit + 0.4, exit + 0.85))
        let global = FilmLabExportStage.shared.trayGlobal
        let endScale = global.width > 0 ? global.width / 120 : 0.25
        return FilmLabExportFolder(count: show.landed, batch: show.total > 1, check: check)
            .scaleEffect(WelcomeMotion.lerp(scale, endScale, e) * bump)
            .position(x: WelcomeMotion.lerp(origin.x + 378 * scale, tray.x, e),
                      y: WelcomeMotion.lerp(origin.y + 272 * scale, tray.y, e) - 40 * sin(.pi * e))
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var progress: some View {
        VStack(spacing: MacMetric.pt(8)) {
            FilmLabExportProgressGroove(value: bar, calm: calm, frozen: show.clockFrozen)
            Text(progressText).font(MacMetric.font(13, .medium)).monospacedDigit()
                .foregroundStyle(Theme.text).lineLimit(1).frame(height: MacMetric.pt(18))
                .accessibilityIdentifier("filmlab.export.estimate")
            HStack(spacing: MacMetric.pt(12)) {
                smallButton(L("Stop")) {
                    show.requestStop()
                    if show.demo { FilmLabExportCheck.stop() } else { MacExportRun.shared.stop() }
                }
                .disabled(show.stopped).accessibilityIdentifier("filmlab.export.curtain.stop")
                smallButton(L("Collapse")) { show.collapse() }.accessibilityIdentifier("filmlab.export.collapse")
            }
        }
        .padding(.horizontal, MacMetric.pt(16)).padding(.vertical, MacMetric.pt(14))
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: MacMetric.pt(10)))
        .overlay { RoundedRectangle(cornerRadius: MacMetric.pt(10)).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5) }
    }
    private func smallButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(MacMetric.font(12, .medium)).foregroundStyle(Theme.text)
                .padding(.horizontal, MacMetric.pt(16)).frame(height: MacMetric.pt(26))
                .background(Theme.card, in: Capsule())
                .overlay { Capsule().strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5) }
                .contentShape(Capsule())
        }.buttonStyle(.plain)
    }
    private var bar: Double {
        // export5 (verify5, item 38): one count everywhere. The files can all be written before the animation has
        // filed their prints, so a batch's bar follows the prints filed (the sticker's and the foot's count): render
        // work may lead it only within the print now on the easel, and it is full only when the last print is filed.
        if show.total > 1 {
            let n = Double(max(show.total, 1)), filed = Double(show.landed)
            return show.landed >= show.total ? 1 : max(filed / n, min(show.fraction, (filed + 0.9) / n))
        }
        if calm { return show.fraction }
        let p = photo ?? show.previous
        return FilmLabExportScan.single(at: t, flash: p?.flash, saved: p?.saved, tempo: p?.k ?? 1)
    }
    private var progressText: String {
        if show.stopped { return L("Stopped") }
        if show.total == 1 { return L("Exporting print…") }
        // The prints filed, as the folder's sticker and the column foot count them (not the files written).
        let count = "\(show.landed) / \(show.total)"
        if show.landed >= show.total { return count }
        // A time left only while files are still being made: once all are written (or all filed) there is none.
        guard show.landed < show.total, show.completed < show.total,
              let seconds = show.estimate.seconds, seconds > 0 else {
            return count + Fmt.dot + (show.completed == 0 ? L("Estimating…") : L("Exporting print…"))
        }
        let (n, unit) = FilmLabExportProgress.rounded(seconds)
        let remaining: String
        switch unit {
        case .seconds: remaining = L("About \(n) seconds left")
        case .minutes: remaining = L("About \(n) minutes left")
        case .hours: remaining = L("About \(n) hours left")
        }
        return count + Fmt.dot + remaining
    }
    private func phase(_ a: Double, _ b: Double) -> Double {
        guard a.isFinite, b.isFinite else { return 0 }
        return WelcomeMotion.phase(t, a, b)
    }
    private func ease(_ t: Double) -> Double { WelcomeMotion.ease(.out, t) }
}

private struct FilmLabExportLightCone: Shape {
    func path(in r: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: r.midX - 14, y: r.minY))
            p.addLine(to: CGPoint(x: r.midX + 14, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.closeSubpath()
        }
    }
}

private struct FilmLabExportProgressGroove: View {
    let value: Double
    let calm: Bool
    let frozen: Bool
    @State private var highWater: Double
    init(value: Double, calm: Bool, frozen: Bool) {
        self.value = value; self.calm = calm; self.frozen = frozen
        _highWater = State(initialValue: min(1, max(0, value)))
    }
    private func fill(width: CGFloat) -> some View {
        Capsule().fill(LinearGradient(colors: [Color(hex: 0xD4AC69), Color(hex: 0x9F743B)],
                                      startPoint: .top, endPoint: .bottom))
            .frame(width: max(0, (width - MacMetric.pt(2)) * highWater), height: MacMetric.pt(4)).padding(.leading, MacMetric.pt(1))
    }
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(hex: 0x0F100F))
                    .overlay { Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.7) }
                if calm {
                    fill(width: geo.size.width).id(highWater).transition(.opacity)
                } else { fill(width: geo.size.width) }
            }
            .animation(frozen ? nil : calm ? .linear(duration: 0.15) : .spring(response: 0.55, dampingFraction: 1), value: highWater)

        }
        .frame(height: MacMetric.pt(6))
        .onChange(of: value, initial: true) { _, value in highWater = max(highWater, min(1, max(0, value))) }
        .onChange(of: frozen) { _, _ in highWater = max(highWater, min(1, max(0, value))) }
        .accessibilityElement().accessibilityLabel(L("Export"))
        .accessibilityValue(Text(highWater, format: .percent.precision(.fractionLength(0))))
    }
}

/// The film passes BEHIND these stamped-steel lips. Short tails protrude on each side.
@MainActor
private struct FilmLabExportCarrierFront: View, Equatable {
    var body: some View {
        Canvas { context, _ in
            let metal = GraphicsContext.Shading.linearGradient(Gradient(colors: [Color(hex: 0x626A61), Color(hex: 0x303930), Color(hex: 0x182019)]),
                                                              startPoint: .zero, endPoint: CGPoint(x: 30, y: 47))
            for r in [CGRect(x: 1, y: 0, width: 147, height: 9), CGRect(x: 0, y: 39, width: 149, height: 8),
                      CGRect(x: 1, y: 9, width: 23, height: 30), CGRect(x: 124, y: 9, width: 24, height: 30)] {
                context.fill(Path(roundedRect: r, cornerRadius: 0.8), with: metal)
            }
            var edge = Path(); edge.move(to: CGPoint(x: 3, y: 1)); edge.addLine(to: CGPoint(x: 146, y: 1))
            edge.move(to: CGPoint(x: 2, y: 40)); edge.addLine(to: CGPoint(x: 147, y: 40))
            context.stroke(edge, with: .color(Color(hex: 0xC4C8B5).opacity(0.6)), lineWidth: 0.5)
            context.fill(Path(roundedRect: CGRect(x: 148, y: 18, width: 21, height: 9), cornerRadius: 1.5), with: metal)
            var tab = Path(); tab.move(to: CGPoint(x: 150, y: 19)); tab.addLine(to: CGPoint(x: 167, y: 19))
            context.stroke(tab, with: .color(Color(hex: 0xADB4A3).opacity(0.5)), lineWidth: 0.5)
            context.fill(Path(ellipseIn: CGRect(x: 138, y: 41, width: 2.5, height: 2.5)), with: .color(Color(hex: 0xA8A790)))
        }
        .frame(width: 171, height: 47).drawingGroup()
    }
}
