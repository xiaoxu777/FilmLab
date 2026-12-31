import Combine
import SwiftUI

@MainActor
struct FilmLabExportCurtain: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(FrameCatalog.self) private var library
    @Environment(AppServices.self) private var model
    @Environment(\.scenePhase) private var phase
    @Environment(\.displayScale) private var displayScale
    @FocusState private var stageFocus: Bool
    private var show: FilmLabExportShow { .shared }
    private var run: MacExportRun { .shared }

    var body: some View {
        if FilmLabExportOptions.animation {
            GeometryReader { geo in
                let stage = FilmLabExportStage.shared
                let space = FilmLabExportCoordinateSpace(local: CGRect(origin: .zero, size: geo.size), global: geo.frame(in: .global))
                let units = FilmLabExportWindowUnits(toWindow: MacMetric.scale * (space.toGlobalScale ?? 1))
                let layout = FilmLabExportLayout(size: geo.size, aspect: 1, problems: false, units: units)
                ZStack {
                    FilmLabExportCurtainCoordinates().allowsHitTesting(false).accessibilityHidden(true)
                    if show.hasRun && !show.ready && !show.curtainHidden {
                        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: show.clockFrozen)) { clock in
                            let t = show.clock(clock.date)
                            FilmLabExportScene(show: show, l: FilmLabExportLayout(size: geo.size, aspect: show.stackAspect(at: t),
                                                                                 problems: !show.problems.isEmpty, units: units),
                                               u: units, t: t,
                                               tray: space.fromGlobal(stage.trayGlobal))
                        }
                        .focusable(show.up).focused($stageFocus).focusEffectDisabled()
                        .onKeyPress(.escape) {
                            FilmLabExportAction.esc.perform(show, router: model.router) ? .handled : .ignored
                        }
                        .onChange(of: show.up && phase == .active && model.router.sheets.isEmpty
                                  && model.router.cover == nil && !MacLibraryBrowser.shared.modal, initial: true) { _, eligible in
                            stageFocus = eligible && FilmLabExportAction.canHandleEscape(in: model.router)
                        }
                        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidEndEditingNotification)
                            .merge(with: NotificationCenter.default.publisher(for: UITextView.textDidEndEditingNotification),
                                   NotificationCenter.default.publisher(for: UIWindow.didBecomeKeyNotification))
                            .receive(on: RunLoop.main)) { _ in
                            if show.up && FilmLabExportAction.canHandleEscape(in: model.router) { stageFocus = true }
                        }
                        .id(show.identity)
                        .task(id: show.clockFrozen ? nil : show.identity) {
                            let token = show.identity
                            while !Task.isCancelled && token == show.identity && !show.ready && !show.curtainHidden && !show.clockFrozen {
                                show.tick()
                                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
                            }
                        }
                    } else if run.isRunning && !show.hasRun && show.inheritedDim > 0 {
                        Color(white: 0.045).opacity(show.inheritedDim)
                    }
                }
                .onChange(of: space, initial: true) { _, value in
                    if CommandLine.arguments.contains("--filmlab-export-rect-log") {
                        FileHandle.standardError.write(Data("exportH scale: local=\(value.local.size) global=\(value.global.size) curtainToGlobal=\(value.toGlobalScale ?? 1) catalyst=\(MacMetric.scale) windowPointsPerLocal=\(units.toWindow) font13Local=\(units.pt(13))\n".utf8))
                    }
                }
                .onChange(of: layout.printBox, initial: true) { _, size in show.configure(box: size, scale: displayScale) }
                .onChange(of: displayScale) { _, scale in show.configure(box: layout.printBox, scale: scale) }
            }
            .onChange(of: phase, initial: true) { _, phase in
                show.setBackground(phase == .background)
                if phase != .active { show.clearHover() } else { follow() }
            }
            .onDisappear { show.setBackground(true) }
            .ignoresSafeArea().allowsHitTesting(show.up)
            .onChange(of: run.lines, initial: true) { old, new in follow(includeFinished: old != new) }
            .onChange(of: run.isRunning) { _, _ in follow() }
            .onChange(of: show.clockFrozen) { wasFrozen, frozen in if wasFrozen && !frozen { follow() } }
            .onChange(of: run.stopping) { _, _ in follow() }
            .onChange(of: reduceMotion || FilmLabExportFlight.calmCheck, initial: true) { _, v in show.setCalm(v) }
            .task(id: show.up ? show.began : nil) {
                guard show.up, let start = show.began, let (delay, action) = FilmLabExportAction.scripted else { return }
                do { try await Task.sleep(for: .seconds(max(0, delay - Date.now.timeIntervalSince(start)))) } catch { return }
                if show.began == start { action.perform(show, router: model.router, scripted: true) }
            }
        }
    }
    private func follow(includeFinished: Bool = false) {
        show.follow(run, includeFinished: includeFinished) { [weak library, weak model] id in
            guard let library, let model else { return nil }
            return FilmLabExportStage.shared.source(id, library: library, model: model)
        }
    }
}

// SwiftUI's global coordinates are still Catalyst scene points. Keep the measured transform
// as well as Catalyst's 0.77; every specified point dimension uses this same conversion.
struct FilmLabExportWindowUnits {
    let toWindow: CGFloat
    func pt(_ points: CGFloat) -> CGFloat { points / toWindow }
    func font(_ points: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: pt(points), weight: weight) }
}

@MainActor
private struct FilmLabExportLayout {
    let size: CGSize
    let lamp: CGRect
    let sheet: CGRect
    /// Every print fits this one box; the folder stands beside the widest print so far.
    let maxBox: CGSize
    var printBox: CGSize { maxBox }
    let endFactor: CGFloat
    let folder: CGPoint
    let folderScale: CGFloat
    let end: CGPoint
    let lineY: CGFloat
    let endLineY: CGFloat

    /// The whole group is centred in the window and grows with it. The dim hides everything beneath.
    init(size: CGSize, aspect: CGFloat, problems: Bool, units u: FilmLabExportWindowUnits) {
        self.size = size
        let k = min(1.6, max(1, size.height / u.pt(760)))
        let printH = size.height * 0.44
        maxBox = CGSize(width: min(printH * 1.5, size.width * 0.46), height: printH)
        let shown = FilmLabExportPrint.fit(min(1.5, max(0.9, aspect)), in: maxBox)
        // The lamp stands 46 over the sheet (34 until 2026-12-26): room for its light to be seen falling.
        let lampH = u.pt(38) * k, gap = u.pt(46) * k
        // Under the print: 28 to the line, 22 line, 9 bar, 12, 36 buttons.
        let below = u.pt(problems ? 129 : 107)
        let y = max(u.pt(24), (size.height - lampH - gap - shown.height - below) / 2)
        let fw = min(printH * 0.455, size.width * 0.2), fh = fw * FilmLabExportFolder.size.height / FilmLabExportFolder.size.width
        folderScale = fw / FilmLabExportFolder.size.width
        let between = u.pt(24) * k
        let cx = size.width / 2 - (between + fw) * 0.45
        lamp = CGRect(x: cx - u.pt(64) * k, y: y, width: u.pt(128) * k, height: lampH)
        sheet = CGRect(x: cx - shown.width / 2, y: lamp.maxY + gap, width: shown.width, height: shown.height)
        folder = CGPoint(x: sheet.maxX + between + fw / 2, y: sheet.maxY - fh / 2)
        lineY = sheet.maxY + u.pt(28)
        // The end: folder, line and buttons as one group, 2x where the window has the room.
        let words = u.pt(14 + (problems ? 92 : 70))
        endFactor = min(2, (size.height * 0.46) / fh)
        let endHeight = fh * endFactor
        end = CGPoint(x: size.width / 2, y: (size.height - endHeight - words) / 2 + endHeight / 2)
        endLineY = end.y + endHeight / 2 + u.pt(14)
    }
}

@MainActor
private struct FilmLabExportScene: View {
    typealias Beat = FilmLabExportBeat
    let show: FilmLabExportShow
    let l: FilmLabExportLayout
    let u: FilmLabExportWindowUnits
    let t: Double
    let tray: CGRect?
    private var centre: CGPoint { CGPoint(x: l.sheet.midX, y: l.sheet.midY) }
    private func age(_ at: Double?) -> Double { at.map { max(0, t - $0) } ?? 0 }
    /// The group arrives once the dim has passed about 60 %, so nothing lies over legible UI.
    private var intro: Double { Beat.ease(min(t, show.collapsedAt ?? t) - Beat.groupIn, Beat.settled - Beat.groupIn) }
    private var checkDraw: Double { Beat.ease(age(show.endAt) - (show.calm ? 0.35 : 0.48), 0.35) }
    private var collapse: Double { Beat.ease(age(show.collapsedAt), 0.6) }
    private var leave: Double { Beat.ease(age(show.exitAt), Beat.ramp) }
    private var light: Double { intro * (1 - Beat.ease(age(show.endRampAt), Beat.ramp)) }
    /// The enlarger's lamp, 0…1 (the owner, 2026-12-26: "导出的放大机动画缺失光打下来的效果"): on as the group settles,
    /// down while a finished sheet leaves, up again on the sheet under it, so each print gets its own exposure.
    /// A sheet that only dissolves (it failed) dims it half as far. Constant with motion reduced: nothing pulses.
    private var lamp: Double {
        let on = Beat.ease(min(t, show.collapsedAt ?? t) - Beat.lampOn, Beat.lampRamp)
        guard !show.calm else { return on }
        let away = show.flights.reduce(0.0) { low, f in
            f.stillAt == nil ? max(low, Beat.lampAway(t - f.start, of: f.duration) * (f.fade ? 0.5 : 1)) : low
        }
        return on * (1 - Beat.lampDip * away)
    }
    private var result: Double { age(show.endAt) >= 0.22 ? 1 : 0 }
    /// The exporting line and buttons leave with the light; the result's come in with the folder. Never both at once.
    private var controlsShown: Double {
        guard let off = show.endRampAt else { return 1 }
        return max(1 - Beat.ease(age(off), 0.25), show.endAt == nil ? 0 : Beat.ease(age(show.endAt) - 0.22, 0.3))
    }
    private var gather: Double { show.calm ? Beat.ease(age(show.endAt), Beat.ramp) : Beat.spring(age(show.endAt), response: 0.58, damping: 0.86) }
    private var home: Double { show.calm ? 0 : Beat.ease(age(show.exitAt) - Beat.ramp, Beat.home) }
    private var folderCentre: CGPoint {
        let target = (tray?.width ?? 0) > 0 ? CGPoint(x: tray!.midX, y: tray!.midY) : CGPoint(x: u.pt(36), y: l.size.height - u.pt(66))
        let gathered = mix(l.folder, l.end, gather)
        let p = mix(gathered, target, home)
        return CGPoint(x: p.x, y: p.y - u.pt(30) * sin(.pi * home))
    }
    private func mix(_ a: CGPoint, _ b: CGPoint, _ x: Double) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * x, y: a.y + (b.y - a.y) * x)
    }
    private var opening: Double {
        guard !show.calm else { return 0 }
        if let land = show.lastFlapLanding, show.flights.contains(where: {
            $0.filed && !$0.fade && $0.stillAt == nil && $0.start <= land && $0.start + Beat.mouth - Beat.flapOpen <= land + 0.22
        }) { return 1 }
        let closing = show.lastFlapLanding.map { 1 - Beat.spring(t - $0, response: 0.35, damping: 0.7) } ?? 0
        let arriving = show.flights.filter { $0.filed && !$0.fade && $0.stillAt == nil }.map {
            Beat.ease(t - $0.start - Beat.mouth + Beat.flapOpen, Beat.flapOpen)
        }.max() ?? 0
        return max(arriving, closing)
    }
    private var squeeze: Double {
        guard !show.calm, let land = show.lastFlapLanding else { return 1 }
        let d = t - land - 0.10
        if d < 0.08 { return 1 - 0.05 * Beat.ease(d, 0.08) }
        if d < 0.20 { return 0.95 + 0.08 * Beat.ease(d - 0.08, 0.12) }
        return 1.03 - 0.03 * Beat.ease(d - 0.20, 0.16)
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Opaque at the plateau, including directly over the live Metal viewer.
            Color(white: 0.045).opacity(show.dim(at: t))
                .contentShape(Rectangle()).onTapGesture { if show.endAt != nil { show.dismissEnd() } }
            apparatus.opacity(light).allowsHitTesting(false).accessibilityHidden(true)
            folder(.back).zIndex(2)
            ForEach(show.flights) { flight in moving(flight) }
            folder(.front).zIndex(4)
            Text("\(show.written) / \(show.total)")
                .font(u.font(22, .medium)).monospacedDigit().foregroundStyle(Theme.text)
                .contentTransition(.numericText(value: Double(show.written)))
                .animation(.easeOut(duration: 0.18), value: show.written)
                .position(x: l.folder.x, y: l.folder.y + FilmLabExportFolder.size.height * l.folderScale / 2 + u.pt(18))
                .opacity(light).allowsHitTesting(false).zIndex(6)
            controls.zIndex(7)
        }
        .frame(width: l.size.width, height: l.size.height, alignment: .topLeading)
        .accessibilityElement(children: .contain).accessibilityIdentifier("filmlab.export.curtain")
    }

    private var apparatus: some View {
        let glow = lamp
        let amber = FilmLabExportMaterials.amber, warm = FilmLabExportMaterials.lampLight
        // The light leaves the lamp just under its slit and has widened to the sheet where it lands.
        let fallTop = l.lamp.maxY - u.pt(3), fallBottom = l.sheet.minY + u.pt(10)
        let fallWidth = l.sheet.width * 0.96
        return ZStack(alignment: .topLeading) {
            // The room's safelight: constant.
            RadialGradient(colors: [amber.opacity(0.055), .clear],
                           center: .top, startRadius: 0, endRadius: l.size.height)
            // The baseboard: the safelight's share, and the lamp's pool round the sheet. Feathered; no edge anywhere.
            EllipticalGradient(stops: [.init(color: amber.opacity(0.07 + 0.13 * glow), location: 0),
                                       .init(color: amber.opacity(0.04 + 0.10 * glow), location: 0.42),
                                       .init(color: amber.opacity(0.012 + 0.036 * glow), location: 0.74),
                                       .init(color: .clear, location: 1)], center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
                .frame(width: max(l.sheet.width, l.sheet.height) * 2.3, height: l.sheet.height * 1.75).position(centre)
            // The light falling: warm, brightest at the lamp, melting into the pool. Blurred, so it has no side to see;
            // the lamp and the sheet are drawn over its ends. Until 2026-12-26 this was 0.13 fading to 0.05 from the
            // lamp to the sheet's middle: all but its first 34 points lay behind the sheet, and those were invisible.
            FilmLabExportCone(top: min(0.6, u.pt(74) / fallWidth))
                .fill(LinearGradient(stops: [.init(color: warm.opacity(0.62), location: 0),
                                             .init(color: warm.opacity(0.34), location: 0.55),
                                             .init(color: warm.opacity(0.22), location: 1)], startPoint: .top, endPoint: .bottom))
                .frame(width: fallWidth, height: fallBottom - fallTop)
                .blur(radius: u.pt(9)).opacity(glow)
                .position(x: centre.x, y: (fallTop + fallBottom) / 2)
            // The slit's own glow, under the lamp's lip.
            EllipticalGradient(colors: [warm.opacity(0.42 * glow), .clear], center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
                .frame(width: l.lamp.width * 1.15, height: l.lamp.height * 1.1)
                .position(x: l.lamp.midX, y: l.lamp.maxY - u.pt(2))
            FilmLabExportLamp(units: u, on: glow).frame(width: l.lamp.width, height: l.lamp.height)
                .position(x: l.lamp.midX, y: l.lamp.midY)
            if let top = show.top {
                let size = fitted(top)
                edges(size).position(centre)
                if let next = show.under {
                    // During a mixed-aspect reveal, only this intersection is fully opaque.
                    // A newer standby may replace these pixels without appearing in a wing.
                    let covered = show.flights.last.map { fitted($0.print) } ?? size
                    face(next).frame(width: min(size.width, covered.width), height: min(size.height, covered.height))
                        .clipped().position(centre)
                        .onAppear { show.mounted(next.id) }.id(next.id)
                }
                face(top)
                    .overlay { sheetLight.opacity(glow) }
                    .mask { revealMask(size) }
                    .shadow(color: .black.opacity(0.12), radius: u.pt(4), y: u.pt(1))
                    .position(centre)
            }
        }
        .frame(width: l.size.width, height: l.size.height)
    }

    /// The lamp's light on the sheet itself: strongest under the lamp, falling off to the far corners. A dodge, so the
    /// print is lit as paper is (its blacks stay black) and goes back to its safelight look when the lamp goes down.
    private var sheetLight: some View {
        EllipticalGradient(stops: [.init(color: FilmLabExportMaterials.sheetLight[0], location: 0),
                                   .init(color: FilmLabExportMaterials.sheetLight[1], location: 0.55),
                                   .init(color: FilmLabExportMaterials.sheetLight[2], location: 1)],
                           center: UnitPoint(x: 0.5, y: 0), startRadiusFraction: 0, endRadiusFraction: 1.1)
            .blendMode(.colorDodge)
    }

    private func edges(_ size: CGSize) -> some View {
        // Paint just the exposed slivers of solid paper. Cutting the full centre out also
        // prevents a bare backing sheet from showing during a mixed-aspect uncover.
        let pad = max(u.pt(16), size.height * 0.06), count = show.edgeCount
        return Canvas { ctx, canvas in
            let page = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
            ctx.translateBy(x: canvas.width / 2, y: canvas.height / 2)
            var rim = Path(page.insetBy(dx: -pad, dy: -pad))
            rim.addRect(page)
            ctx.clip(to: rim, style: FillStyle(eoFill: true))
            for i in (0..<count).reversed() {
                var layer = ctx
                layer.translateBy(x: u.pt(CGFloat(i + 1)), y: u.pt(CGFloat(i + 1)))
                layer.rotate(by: .degrees([1.2, -2.0, 2.6][i]))
                layer.fill(Path(page), with: .color(FilmLabExportMaterials.edge))
            }
        }
        .frame(width: size.width + 2 * pad, height: size.height + 2 * pad)
    }

    // When the new aspect extends past the previous sheet, reveal those wings continuously.
    // The centre was already mounted under the old face. It keeps precisely the same pixels.
    @ViewBuilder private func revealMask(_ size: CGSize) -> some View {
        if let old = show.flights.last {
            let before = fitted(old.print)
            let p = Beat.ease(age(old.start), old.fade ? Beat.fade : Beat.lift + 0.12)
            let w = min(size.width, before.width), h = min(size.height, before.height)
            if old.fade {
                ZStack {
                    Rectangle().opacity(p)
                    Rectangle().frame(width: w, height: h)
                }
            } else {
                Rectangle().frame(width: w + (size.width - w) * p, height: h + (size.height - h) * p)
            }
        } else { Rectangle() }
    }
    private func fitted(_ print: FilmLabExportPrint) -> CGSize { FilmLabExportPrint.fit(print.aspect, in: l.printBox) }
    private func face(_ print: FilmLabExportPrint) -> some View {
        let size = fitted(print)
        return Image(decorative: print.image, scale: 1).resizable()
            .frame(width: size.width, height: size.height)
    }
    private func folder(_ layer: FilmLabExportFolder.Layer) -> some View {
        let scale = l.folderScale * (1 + (l.endFactor - 1) * gather)
        let endScale = (tray?.width ?? 0) > 0 ? tray!.width / FilmLabExportFolder.size.width : u.pt(0.25)
        let drawing = FilmLabExportFolder(count: show.filed, check: show.stopped || !show.problems.isEmpty ? 0 : checkDraw,
                                   layer: layer, opening: opening,
                                   edgeArrival: Beat.ease(age(show.landedAt) - (show.calm ? 0 : 0.10), show.calm ? Beat.fade : 0.25), calm: show.calm, point: u.pt(1) / scale)
        return ZStack(alignment: .topLeading) {
            if show.calm {
                let crossfade = Beat.unit(age(show.endAt), Beat.fade)
                drawing.scaleEffect(l.folderScale).position(l.folder).opacity(1 - crossfade)
                drawing.scaleEffect(l.folderScale * l.endFactor).position(l.end).opacity(crossfade)
            } else {
                drawing.scaleEffect(x: 1 / squeeze, y: squeeze, anchor: .bottom)
                    .scaleEffect(scale + (endScale - scale) * home)
                    .position(folderCentre)
            }
        }
            .opacity(intro * (1 - collapse) * (show.calm || show.written == 0 ? 1 - leave : 1))
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    @ViewBuilder private func moving(_ f: FilmLabExportShow.Flight) -> some View {
        let d = max(0, (f.stillAt ?? t) - f.start)
        if f.fade {
            face(f.print).position(centre).opacity(intro * (1 - collapse) * (1 - Beat.unit(d, Beat.fade)))
                .allowsHitTesting(false).accessibilityHidden(true).zIndex(5)
        } else {
            let size = fitted(f.print)
            let fw = FilmLabExportFolder.size.width * l.folderScale
            let fh = FilmLabExportFolder.size.height * l.folderScale
            let atMouth = f.stillAt == nil ? opening : Beat.ease(d - Beat.mouth + Beat.flapOpen, Beat.flapOpen)
            let flapHeight = FilmLabExportFolder.size.height - FilmLabExportFolder.frontTop - FilmLabExportFolder.openDrop * atMouth
            let lip = l.folder.y + fh / 2 - flapHeight * l.folderScale * (f.stillAt == nil ? squeeze : 1)
            let small = min(0.20, fw * 0.82 / size.width, fh * 0.66 / size.height)
            let turn = Double(4 + f.id % 5) * (f.id.isMultiple(of: 2) ? 1 : -1)
            let rad = abs(turn) * .pi / 180
            let halfH = small * (size.height * cos(rad) + size.width * sin(rad)) / 2
            let lift = Beat.ease(d, Beat.lift)
            // Normalize the approach at contact. The spring's over-travel is reserved for depth
            // inside the pocket; there is no horizontal overshoot through its sides.
            let elapsed = d - Beat.lift
            let vertical = Beat.ease(elapsed, Beat.approach)
            let spring = Beat.spring(elapsed, response: 0.64, damping: 0.82)
                / Beat.spring(Beat.approach, response: 0.64, damping: 0.82)
            let p = min(1, 0.72 * spring + 0.28 * vertical)
            let depth = Beat.spring(d - Beat.mouth, response: 0.31, damping: 0.80)
            let startY = centre.y - u.pt(3) * lift
            let mouthY = lip - halfH
            let arch = min(u.pt(24), l.sheet.height * 0.18) * 4 * vertical * (1 - vertical)
            let arcY = startY + (mouthY - startY) * vertical - arch
            // Clear the stack sideways first. The remaining third of the horizontal travel
            // and the downward arc continue all the way to contact.
            let across = 0.65 * (1 - pow(1 - p, 8)) + 0.35 * vertical
            let x = centre.x + (l.folder.x - centre.x) * across
            let s = small + (1 + 0.03 * lift - small) * pow(1 - Beat.ease(elapsed, 0.36), 1.4)
            let halfWidth = s * (size.width * cos(rad * p) + size.height * sin(rad * p)) / 2
            let halfHeight = s * (size.height * cos(rad * p) + size.width * sin(rad * p)) / 2
            // A wide sheet can reach over the flap before its centre does. Bring its lower
            // corner above the actual lip before their silhouettes first overlap.
            let clearance = u.pt(40)
            let near = Beat.ease(x + halfWidth - (l.folder.x - fw / 2) + clearance, clearance)
            let ceiling = lip - halfHeight - u.pt(8) * (1 - vertical)
            let y = arcY - near * Beat.ease(elapsed - 0.06, Beat.approach * 0.6) * max(0, arcY - ceiling)
            let inside = d >= Beat.mouth
            face(f.print)
                .shadow(color: .black.opacity(0.12 + 0.035 * lift), radius: u.pt(4 + 2 * lift), y: u.pt(1 + lift))
                .scaleEffect(s).rotationEffect(.degrees(turn * p))
                .position(x: x, y: y + depth * (halfH * 2 + u.pt(4)))
                .frame(width: l.size.width, height: l.size.height)
                .mask {
                    if inside {
                        Rectangle().frame(width: fw, height: max(1, l.folder.y + fh / 2))
                            .position(x: l.folder.x, y: (l.folder.y + fh / 2) / 2)
                    } else { Rectangle() }
                }
                .opacity(intro * (1 - collapse) * (1 - Beat.unit(age(f.stillAt), Beat.fade))).zIndex(inside ? 3 : 5)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    private var controls: some View {
        let barSpace = u.pt(9) * (1 - result)
        let height = u.pt(show.problems.isEmpty ? 70 : 92) + barSpace
        let top = l.lineY + (l.endLineY - l.lineY) * gather
        return VStack(spacing: 0) {
            Text(show.endAt != nil || show.stopped ? summary : progress)
                .font(u.font(show.endAt != nil || show.stopped ? 16 : 13, show.endAt != nil || show.stopped ? .semibold : .medium))
                .monospacedDigit().foregroundStyle(Theme.text).lineLimit(1).frame(height: u.pt(22))
                .accessibilityIdentifier("filmlab.export.estimate").allowsHitTesting(false)
            if !show.problems.isEmpty {
                let why = show.problemText
                Text(why).font(u.font(12)).foregroundStyle(Theme.danger).lineLimit(1).truncationMode(.middle)
                    .help(why).frame(height: u.pt(16)).padding(.top, u.pt(6)).allowsHitTesting(false)
            }
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.13))
                Capsule().fill(Theme.accent).frame(width: max(0, barWidth * show.fraction))
            }
            .frame(width: barWidth, height: u.pt(3))
            .frame(height: barSpace, alignment: .bottom).clipped().opacity(1 - result).allowsHitTesting(false)
            FilmLabExportButtons(show: show, units: u, resultOpacity: result)
                .padding(.top, u.pt(12))
        }
        .frame(width: max(l.sheet.width, u.pt(440)), height: height, alignment: .top)
        .position(x: centre.x + (l.end.x - centre.x) * gather, y: top + height / 2)
        .opacity(intro * (1 - collapse) * (1 - leave) * controlsShown)
    }
    private var barWidth: CGFloat { min(l.sheet.width, l.sheet.height * 1.1) }
    private var summary: String {
        FilmLabExportResult.text(saved: show.written, problems: show.failureCount, stopped: show.stopped)
    }
    private var progress: String {
        if show.total == 1 { return L("Exporting print…") }
        let count = L("Exporting") + " \(show.written) / \(show.total)"
        guard show.completed < show.total, let s = show.estimate.seconds, s > 0 else { return count }
        let (n, unit) = FilmLabExportProgress.rounded(s)
        switch unit {
        case .seconds: return count + Fmt.dot + L("About \(n) seconds")
        case .minutes: return count + Fmt.dot + L("About \(n) minutes")
        case .hours: return count + Fmt.dot + L("About \(n) hours")
        }
    }
}
