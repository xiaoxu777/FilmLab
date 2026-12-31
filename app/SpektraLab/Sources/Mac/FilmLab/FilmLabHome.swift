//  FilmLabHome.swift — FilmLab's home page, its 普通版 / 专业版 switch, and the bar's way back to it.
//
//  The owner, 2026-11-22: "交付也好，冲洗也好，目前很多功能都很专业 … 我希望可以有一个按钮来切换专业版和普通版。然后要有一个
//  类似项目的主界面". So:
//
//  - **The home page** (`FilmLabHomeView`) is over the window when FilmLab opens: every folder, catalog or session
//    the library has opened is a project card — its first picture, its name, how many pictures, when it was last
//    opened — and a card opens that project in 图库. A large Open Folder… makes a new one. The bar's house
//    (`FilmLabHomeButton`) brings it back from any mode.
//  - **普通版 / 专业版** (`ProModeSwitch`): one switch, in the bar and on the home page. 普通版 keeps each mode to its
//    everyday controls (图库 · 冲洗 · 导出; in 冲洗 the film, the paper, Exposure, White Balance and a Film Edge
//    switch; in 导出 Format, Quality, Size and Save to). 专业版 is everything SpektraLab has. What an edit holds is
//    never changed by the switch: it only decides what is shown.
//
//  The welcome tour that runs the first time is FilmLabWelcome.swift.

import ImageIO
import SwiftUI
import UIKit

/// What is over the window: the home page, the welcome tour.
@MainActor
@Observable
final class FilmLabHome {
    static let shared = FilmLabHome()

    private init() { FilmLabCheckArgs.applyMode() }
    static let welcomedKey = "filmlab.welcomed"

    /// The home page is over the window. On at every launch.
    /// On at every launch; `--no-home` leaves it off, for a check that captures the window itself (`--capture-window`).
    var shown = !CommandLine.arguments.contains("--no-home")
    /// The welcome tour is over the window: the first launch, or asked for again (Help, the home page), or a check's
    /// launch (`--filmlab-welcome PAGE`, `WelcomeCheck`).
    var welcome = WelcomeCheck.on || !UserDefaults.standard.bool(forKey: FilmLabHome.welcomedKey) {
        didSet {
            if welcome && !oldValue {
                holdEntrance()
                FilmLabOpening.shared.replay()
            }
        }
    }

    /// A run belongs to a visible visit, not to a view's lifetime (the greeting keeps the root mounted).
    private(set) var entrance = 0
    private(set) var entrancePlayed = false
    private(set) var entranceLong = true
    @ObservationIgnored private var hasEntered = false
    @ObservationIgnored private var leavingWelcome = false
    @ObservationIgnored private var entranceTask: Task<Void, Never>?
    @ObservationIgnored private var returnCheckStarted = false
    @ObservationIgnored private var returnCheckTask: Task<Void, Never>?
    @ObservationIgnored private var replayCheckStarted = false
    @ObservationIgnored private var replayCheckTask: Task<Void, Never>?

    /// The footer is last in reading order and reports the animation's actual removed completion,
    /// including its stagger/spring. The check survives the one-second unmount of the home view.
    func entranceFinished(run: Int, hasSelectedProject: @escaping @MainActor () -> Bool) {
        guard entrance == run, entrancePlayed, shown, !welcome else { return }
        FilmLabOpening.shared.log("home entrance finished; long=\(entranceLong); run=\(run)")
        armReplayCheck()
        guard !returnCheckStarted, FilmLabCheckCopy.isOne,
              let seconds = FilmLabCheckArgs.value("--filmlab-home-return-after").flatMap(Double.init),
              seconds.isFinite, seconds >= 0 else { return }
        returnCheckStarted = true
        FilmLabOpening.shared.log("home return check armed; \(seconds)s after first completed entrance")
        returnCheckTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self else { return }
            guard self.shown, !self.welcome, hasSelectedProject() else {
                FilmLabOpening.shared.log("home return check skipped; shown=\(self.shown), welcome=\(self.welcome), selectedProject=\(hasSelectedProject())")
                return
            }
            FilmLabOpening.shared.log("home return check hideHome(); selected project present")
            self.hideHome()
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard !self.shown, !self.welcome, hasSelectedProject() else {
                FilmLabOpening.shared.log("home return check showHome skipped; home/tour/selected project changed")
                return
            }
            FilmLabOpening.shared.log("home return check showHome(); short entrance nominal <=0.35s, slow=\(HomeEntranceMotion.slow)")
            self.showHome()
        }
    }

    private func armReplayCheck() {
        guard !replayCheckStarted, FilmLabCheckCopy.isOne,
              let seconds = FilmLabCheckArgs.value("--filmlab-home-replay-after").flatMap(Double.init),
              seconds.isFinite, seconds >= 0 else { return }
        replayCheckStarted = true
        FilmLabOpening.shared.log("home replay check armed; \(seconds)s after first settled entrance")
        replayCheckTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            // At S=0 the first entrance can finish before the launch lease's last backdrop turn.
            while FilmLabOpening.shared.active {
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
            }
            guard let self, self.shown, !self.welcome else { return }
            FilmLabOpening.shared.log("home replay check fired")
            self.welcome = true
        }
    }

    func finishWelcome() {
        guard welcome else { return }
        // A check's tour leaves the settings as it found them.
        if !WelcomeCheck.on && !FilmLabOpening.shared.replaying { UserDefaults.standard.set(true, forKey: Self.welcomedKey) }
        leavingWelcome = true
        let waiting = entrance
        withAnimation(.easeInOut(duration: 0.45), completionCriteria: .removed) {
            welcome = false
        } completion: { [self] in
            guard entrance == waiting else { return }
            leavingWelcome = false
            playEntrance()
        }
    }

    /// The immersive opening owns dismissal. Prepare behind its invisible surface, then start the
    /// long entrance on the exact turn that the restored normal window starts fading into view.
    func openingWelcome(reveal: Bool) {
        if !reveal {
            if !WelcomeCheck.on && !FilmLabOpening.shared.replaying { UserDefaults.standard.set(true, forKey: Self.welcomedKey) }
            holdEntrance()
            leavingWelcome = true
            withAnimation(nil) { welcome = false }
        } else {
            leavingWelcome = false
            entranceTask?.cancel()
            entranceTask = nil
            guard shown, !welcome, !entrancePlayed else { return }
            entranceLong = true
            entrance += 1
            entrancePlayed = true
            hasEntered = true
        }
    }

    func showHome() {
        guard !shown else { return }
        holdEntrance()
        // Mount at the start position. The modules own the motion, including Reduce Motion's plain fades.
        withAnimation(nil) { shown = true }
        // Also covers a return that interrupts the old page's removal before SwiftUI calls onAppear again.
        homeAppeared()
    }
    /// The home page goes, and 新建项目's sheet with it: a project opened leaves nothing of the page behind.
    func hideHome() {
        entranceTask?.cancel()
        entranceTask = nil
        entrance += 1
        leavingWelcome = false
        if FilmLabNewProject.shared.shown { FilmLabNewProject.shared.close() }
        withAnimation(.easeInOut(duration: 0.3)) { shown = false }
    }

    func homeAppeared() {
        guard !leavingWelcome else { return }
        playEntrance()
    }

    private func holdEntrance() {
        entranceTask?.cancel()
        entranceTask = nil
        entrance += 1
        leavingWelcome = false
        entranceLong = !hasEntered
        withAnimation(nil) { entrancePlayed = false }
    }

    private func playEntrance() {
        guard shown, !welcome, !entrancePlayed, entranceTask == nil else { return }
        entranceLong = !hasEntered
        entrance += 1
        let run = entrance
        entranceTask = Task { @MainActor in
            // Commit an invisible first frame before changing the flag, even on an ordinary launch.
            do { try await Task.sleep(for: .seconds(HomeEntranceMotion.startDelay * HomeEntranceMotion.slow)) }
            catch { return }
            guard entrance == run, shown, !welcome else { return }
            entrancePlayed = true
            hasEntered = true
            entranceTask = nil
        }
    }

    /// 普通版 or 专业版. Turning 专业版 off while 编辑 is in front goes to 冲洗 (编辑 is 专业版's).
    func setPro(_ on: Bool) {
        guard on != ProMode.shared.on else { return }
        withAnimation(FilmLabSpring.slide(reduce: UIAccessibility.isReduceMotionEnabled)) {
            ProMode.shared.on = on
            if !on, let dev = MacShellBar.shared.develop, dev.surface == .edit { dev.chooseSurface(.develop) }
        }
    }
}

// MARK: - the switch

/// 普通 | 专业, a capsule with a sliding thumb. `large` is the home page's and the welcome's.
struct ProModeSwitch: View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    var large = false
    @Namespace private var thumb

    var body: some View {
        let pro = ProMode.shared.on
        HStack(spacing: 0) {
            segment(L("Simple"), symbol: "sparkles", selected: !pro) { FilmLabHome.shared.setPro(false) }
            segment(L("Pro"), symbol: "slider.horizontal.3", selected: pro) { FilmLabHome.shared.setPro(true) }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: MacMetric.pt(large ? 9 : 8), style: .continuous).fill(Theme.card))
        .fixedSize()
        .animation(FilmLabSpring.select(reduce: reduce), value: pro)
        .help(L("Simple shows the everyday controls; Pro shows every tool."))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Simple or Pro"))
        .accessibilityIdentifier("filmlab.promode")
    }

    private func segment(_ title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: MacMetric.pt(large ? 6 : 4)) {
                if large { Image(systemName: symbol).font(MacMetric.font(12, .semibold)) }
                Text(title).font(MacMetric.font(large ? 13 : 11.5, .semibold)).fixedSize()
            }
            .foregroundStyle(selected ? Theme.onSelection : Theme.secondaryText)
            .padding(.horizontal, MacMetric.pt(large ? 16 : 10))
            .frame(height: MacMetric.pt(large ? 30 : 20))
            .background {
                if selected {   // design A: selection is white, a rounded tab in a rounded tray
                    RoundedRectangle(cornerRadius: MacMetric.pt(large ? 7 : 6), style: .continuous).fill(Theme.selection)
                        .matchedGeometryEffect(id: "thumb", in: thumb, properties: FilmLabSpring.reduced(reduce) ? [] : .frame)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.97))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The bar's house: the home page, from any mode.
struct FilmLabHomeButton: View {
    var body: some View {
        Button { FilmLabHome.shared.showHome() } label: {
            Image(systemName: "house").font(MacMetric.font(14)).foregroundStyle(Theme.secondaryText)
                .frame(width: MacMetric.pt(26), height: MacMetric.pt(22)).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.97))
        .help(L("Home"))
        .accessibilityLabel(L("Home"))
        .accessibilityIdentifier("filmlab.bar.home")
    }
}

// MARK: - the home page

@MainActor private enum HomeEntranceMotion {
    static let slow: Double = {
        guard let n = FilmLabCheckArgs.value("--filmlab-home-slow").flatMap(Double.init), n.isFinite, n > 0 else { return 1 }
        return n
    }()
    static let startDelay = 0.016
    static let launchDuration = 0.55
    static let returnDuration = 0.3
    static let fadeDuration = 0.25
    static let insertionDuration = 0.18
    static let launchStep = 0.05
    static let returnStep = 0.018
    // Include the initial frame and stagger in the 0.9 s / 0.35 s nominal envelopes.
    // The return uses a finite ease-out, so a spring's settling tail cannot overrun its 0.35 s budget.
    static let launchDelayBudget = 0.334
    static let returnDelayBudget = 0.034
    static let lastProjectIndex = 10

    static func delay(index: Int, lastIndex: Int, long: Bool) -> Double {
        // Keep reading order, but compress the step when the spring plus the stagger would overrun the visit.
        let step = min(long ? launchStep : returnStep,
                       (long ? launchDelayBudget : returnDelayBudget) / Double(max(lastIndex, 1)))
        return Double(min(index, lastIndex)) * step * slow
    }
}

private struct HomeEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduce
    let index: Int
    let lastIndex: Int
    let played: Bool
    let long: Bool
    var finished: (() -> Void)? = nil
    @State private var mounted = false
    @State private var visible = false

    func body(content: Content) -> some View {
        let calm = reduce || UIAccessibility.isReduceMotionEnabled || FilmLabSpring.calmCheck
        let duration = (long ? HomeEntranceMotion.launchDuration : HomeEntranceMotion.returnDuration) * HomeEntranceMotion.slow
        let motion: Animation = calm ? .easeOut(duration: HomeEntranceMotion.fadeDuration * HomeEntranceMotion.slow)
            : long ? .spring(duration: duration, bounce: 0.22) : .easeOut(duration: duration)
        content
            .opacity(visible ? 1 : 0)
            .offset(y: visible || calm ? 0 : MacMetric.pt(long ? 12 : 6))
            // A lazy card born after this flag changed is already at rest; no per-card onAppear timer.
            .onChange(of: played, initial: true) { _, played in
                if !mounted {
                    mounted = true
                    if played {
                        visible = true
                        finished?()
                        return
                    }
                }
                guard played else {
                    var reset = Transaction(animation: nil)
                    reset.disablesAnimations = true
                    withTransaction(reset) { visible = false }
                    return
                }
                withAnimation(motion.delay(HomeEntranceMotion.delay(index: index, lastIndex: lastIndex, long: long)),
                              completionCriteria: .removed) { visible = true } completion: { finished?() }
            }
    }
}

private extension View {
    func homeEntrance(index: Int, lastIndex: Int, played: Bool, long: Bool, finished: (() -> Void)? = nil) -> some View {
        modifier(HomeEntrance(index: index, lastIndex: lastIndex, played: played, long: long, finished: finished))
    }
}

struct FilmLabHomeView: View {
    @Environment(AppServices.self) private var model
    @Environment(AppRouter.self) private var router
    @State private var refused: String?
    @Environment(\.accessibilityReduceMotion) private var reduceDeleteMotion
    private var deletion: FilmLabProjectDelete { .shared }

    private var home: FilmLabHome { .shared }

    var body: some View {
        let store = MacLibraryUI.store(model)
        let listed = store.sources.filter { $0.kind != .appLibrary }
            .sorted { ($0.openedAt ?? $0.addedAt) > ($1.openedAt ?? $1.addedAt) }
        let projects = deletion.presented(listed)
        let footerIndex = projects.isEmpty ? 2 : min(4 + projects.count, HomeEntranceMotion.lastProjectIndex + 1)
        let entranceRun = home.entrance
        ZStack {
            // Design A: the plain graphite ground, no moving glow (2026-11-24).
            Theme.background.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                header(store, hasProjects: !projects.isEmpty)
                    .padding(.horizontal, MacMetric.pt(40))
                    .padding(.top, MacMetric.pt(26))
                    .homeEntrance(index: 0, lastIndex: footerIndex, played: home.entrancePlayed, long: home.entranceLong)
                if projects.isEmpty {
                    emptyState(store)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .homeEntrance(index: 1, lastIndex: footerIndex, played: home.entrancePlayed, long: home.entranceLong)
                } else {
                    ScrollViewReader { scroll in
                        ScrollView(.vertical) {
                            VStack(alignment: .leading, spacing: MacMetric.pt(24)) {
                                // 继续冲洗 (the last project) beside 新建项目 / 导入.
                                HStack(alignment: .top, spacing: MacMetric.pt(16)) {
                                    if let last = projects.first {
                                        HomeContinueCard(source: last, open: { open(last, store) })
                                            .id(FilmLabShredder.Card.featured(last.id))
                                            .opacity(deletion.hides(.featured(last.id)) ? 0 : 1)
                                            .contextMenu {
                                                Button(L("Delete Project…"), role: .destructive) {
                                                    deletion.request(last, at: .featured(last.id), projects: listed,
                                                                     store: model.macLibrary)
                                                }
                                            }
                                            .layoutPriority(1)
                                            .homeEntrance(index: 1, lastIndex: footerIndex, played: home.entrancePlayed, long: home.entranceLong)
                                    }
                                    newRollCard(store)
                                        .frame(minWidth: MacMetric.pt(300), maxWidth: MacMetric.pt(380))
                                        .homeEntrance(index: 2, lastIndex: footerIndex, played: home.entrancePlayed, long: home.entranceLong)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                HStack(alignment: .firstTextBaseline, spacing: MacMetric.pt(8)) {
                                    Text(L("All projects")).font(MacMetric.font(15, .bold)).foregroundStyle(Theme.text)
                                    Text("\(projects.count)").font(MacMetric.font(12)).monospacedDigit().foregroundStyle(Theme.dim)
                                    Spacer(minLength: 0)
                                }
                                .homeEntrance(index: 3, lastIndex: footerIndex, played: home.entrancePlayed, long: home.entranceLong)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: MacMetric.pt(200), maximum: MacMetric.pt(300)),
                                                             spacing: MacMetric.pt(16))],
                                          alignment: .leading, spacing: MacMetric.pt(20)) {
                                    ForEach(Array(projects.enumerated()), id: \.element.id) { i, source in
                                        ProjectCard(source: source, selected: source.id == store.selectedSourceID,
                                                    dropping: FilmLabDrop.shared.hover == source.id,
                                                    open: { open(source, store) },
                                                    remove: {
                                                        deletion.request(source, at: .grid(source.id), projects: listed,
                                                                         store: model.macLibrary)
                                                    })
                                            .opacity(deletion.hides(.grid(source.id)) ? 0 : 1)
                                            .id(source.id)
                                            // Its frame, in the window's points: a drag over it is told by where it is (`FilmLabDrop`).
                                            .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { FilmLabDrop.shared.cards[source.id] = $0 }
                                            .onDisappear { FilmLabDrop.shared.cards[source.id] = nil }
                                            .homeEntrance(index: min(4 + i, HomeEntranceMotion.lastProjectIndex), lastIndex: footerIndex,
                                                          played: home.entrancePlayed, long: home.entranceLong)
                                            // A new identity inserted by an import fades without resetting the visit. Lazy mounting of
                                            // an existing ForEach identity on scroll does not insert a new project.
                                            .transition(.opacity.animation(.easeOut(duration: HomeEntranceMotion.insertionDuration * HomeEntranceMotion.slow)))
                                    }
                                }
                            }
                            .padding(.horizontal, MacMetric.pt(40))
                            .padding(.vertical, MacMetric.pt(22))
                            .opacity(deletion.veiled ? 0 : 1)
                        }
                        .scrollIndicators(.automatic)
                        .task(id: home.shown && !home.welcome && home.entrancePlayed ? listed.map(\.id) : []) {
                            guard let source = deletion.checkProject(in: listed) else { return }
                            // A check may aim at the large 继续冲洗 card instead of the project's card in the grid.
                            let large = CommandLine.arguments.contains("--filmlab-delete-featured") && source.id == projects.first?.id
                            let card: FilmLabShredder.Card = large ? .featured(source.id) : .grid(source.id)
                            if large { scroll.scrollTo(card, anchor: .top) } else { scroll.scrollTo(source.id, anchor: .center) }
                            await Task.yield()
                            guard !Task.isCancelled else { return }
                            deletion.request(source, at: card, projects: listed,
                                             store: model.macLibrary, check: true)
                        }
                    }
                }
                footer(store)
                    .padding(.horizontal, MacMetric.pt(40))
                    .padding(.bottom, MacMetric.pt(22))
                    .homeEntrance(index: footerIndex, lastIndex: footerIndex, played: home.entrancePlayed, long: home.entranceLong) {
                        home.entranceFinished(run: entranceRun, hasSelectedProject: { store.selectedSource != nil })
                    }
            }
            // Under 新建项目's sheet the page is neither pressed nor read: a press meant for the sheet (its ×, by
            // VoiceOver or Accessibility Keyboard) never lands on a card under it.
            .accessibilityHidden(FilmLabNewProject.shared.shown || deletion.busy)
            .disabled(deletion.busy)
            .allowsHitTesting(!FilmLabNewProject.shared.shown && !deletion.busy)
        }
        // 新建项目's sheet, over the page (not Finder's panel first: the photos are dropped onto it).
        .overlay {
            if FilmLabNewProject.shared.shown {
                FilmLabNewProjectSheet(store: store, router: router)
            }
        }
        .overlayPreferenceValue(FilmLabShredder.Faces.self) { faces in
            GeometryReader { geo in
                ZStack {
                    if deletion.preparing { ProgressView().controlSize(.large).allowsHitTesting(false) }
                    if let flight = deletion.flight { FilmLabShredder.Overlay(flight: flight) }
                    if deletion.plan != nil || deletion.problem != nil {
                        FilmLabProjectDeleteSheet(deletion: deletion) {
                            let face = deletion.card.flatMap { faces[$0] }
                            let shot = face.flatMap { face -> FilmLabShredder.Shot? in
                                let rect = geo[face.bounds]
                                guard rect.width > 0, rect.height > 0 else { return nil }
                                return face.render(rect.size).map { .init(image: $0, frame: rect) }
                            }
                            deletion.confirm(store: model.macLibrary, reduce: reduceDeleteMotion, shot: shot)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .allowsHitTesting(deletion.busy)
        }
        .onDisappear { deletion.cancel() }
        .onAppear {
            home.homeAppeared()
            FilmLabCheckCorner.startIfAsked()
            FilmLabImportProbe.shared?.start(model: model) { openFolder(store) }
            HDRProbe.startIfAsked(model)   // edr9 round 9: a check copy's `--hdr-probe` (HDRProbe.swift); nothing otherwise
            // A check's launch, for `--capture-window`: the sheet with a folder in it, or the first card lit as a drag lights it.
            if let path = FilmLabCheckArgs.value("--filmlab-newproject") {
                FilmLabNewProject.shared.open(with: [URL(fileURLWithPath: path, isDirectory: true)])
            }
            if FilmLabCheckArgs.value("--filmlab-drop-hover") != nil {
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    FilmLabDrop.shared.hover = store.sources.filter { $0.kind != .appLibrary }
                        .sorted { ($0.openedAt ?? $0.addedAt) > ($1.openedAt ?? $1.addedAt) }.dropFirst().first?.id
                }
            }
        }
        .accessibilityIdentifier("filmlab.home")
    }

    private func header(_ store: any MacLibraryData, hasProjects: Bool) -> some View {
        HStack(alignment: .center, spacing: MacMetric.pt(12)) {
            NegativeMark(size: MacMetric.pt(30))
            VStack(alignment: .leading, spacing: MacMetric.pt(1)) {
                Text(Brand.name).font(MacMetric.font(19, .bold)).foregroundStyle(Theme.text)
                Text(FilmLabGreeting.name.map { L("Hello, \($0).") }
                     ?? (hasProjects ? L("Welcome back.") : L("Raw files in, film out.")))
                    .font(MacMetric.font(12)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Spacer(minLength: MacMetric.pt(16))
        }
        .background {
            if store.selectedSource != nil, !home.welcome, !deletion.busy {
                Button(action: { home.hideHome() }) { Color.clear }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])
                .frame(width: 0, height: 0)
                .opacity(0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    /// 新建项目 / 导入: a dashed card beside 继续冲洗 — what goes where, and the two ways in (design A).
    private func newRollCard(_ store: any MacLibraryData) -> some View {
        VStack(spacing: MacMetric.pt(12)) {
            Image(systemName: "sdcard").font(.system(size: MacMetric.pt(28), weight: .light)).foregroundStyle(Theme.secondaryText)
            Text(L("Start a new roll")).font(MacMetric.font(16, .semibold)).foregroundStyle(Theme.text)
            Text(L("Drop a card or folder")).font(MacMetric.font(13)).foregroundStyle(Theme.secondaryText)
            Text(verbatim: "RAW · DNG · JPEG").font(MacMetric.font(11.5)).foregroundStyle(Theme.dim)
            rollActions(store)
        }
        .multilineTextAlignment(.center)
        .padding(MacMetric.pt(18))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Theme.field, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
        .background { Color.clear.contentShape(Rectangle()).onTapGesture { FilmLabNewProject.shared.open() } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filmlab.home.newcard")
    }

    private func rollActions(_ store: any MacLibraryData) -> some View {
        HStack(spacing: MacMetric.pt(12)) {
            CapsuleButton(title: L("Import Photos…"), height: MacMetric.pt(36)) { openFolder(store) }
                .accessibilityIdentifier("filmlab.home.open")
            CapsuleButton(title: L("New Project"), primary: false, height: MacMetric.pt(36)) { FilmLabNewProject.shared.open() }
                .accessibilityIdentifier("filmlab.home.new")
        }
    }

    private var storageLine: some View {
        let imports = FilmLabImport.shared
        return HStack(spacing: MacMetric.pt(5)) {
            Text(L("Photos stored in \(imports.folderShown)"))
                .lineLimit(1).truncationMode(.middle)
                .help(imports.folder.path)
            Text(verbatim: "·").accessibilityHidden(true)
            Button(L("Change…")) { Task { await imports.chooseFolder() } }
                .buttonStyle(.plain).fixedSize()
                .foregroundStyle(Theme.secondaryText)
                .accessibilityLabel(L("Change Local Photo Folder"))
                .accessibilityValue(imports.folderShown)
                .accessibilityIdentifier("filmlab.home.storage")
        }
        .font(MacMetric.font(12)).foregroundStyle(Theme.dim)
    }

    private func emptyState(_ store: any MacLibraryData) -> some View {
        VStack(spacing: MacMetric.pt(18)) {
            FilmStripLoop(height: MacMetric.pt(86))
                .frame(maxWidth: MacMetric.pt(520))
                .mask(LinearGradient(colors: [.clear, .black, .black, .clear], startPoint: .leading, endPoint: .trailing))
            // The title straight over its buttons (the owner, 2026-11-25, of the line that was under it: "这行字直接删掉").
            Text(L("Your first roll")).font(MacMetric.font(20, .bold)).foregroundStyle(Theme.text)
            rollActions(store).frame(width: MacMetric.pt(300))
            .padding(.top, MacMetric.pt(2))
            Text(L("Or drag them onto this page.")).font(MacMetric.font(12)).foregroundStyle(Theme.dim)
            if let refused {
                Text(L(shown: refused)).font(MacMetric.font(12)).foregroundStyle(Theme.danger)
            }
        }
        .padding(MacMetric.pt(30))
    }

    private func footer(_ store: any MacLibraryData) -> some View {
        let tour = Button { withAnimation(.easeInOut(duration: 0.4)) { home.welcome = true } } label: {
            Label(L("Show the Welcome Tour"), systemImage: "play.circle")
                .font(MacMetric.font(12, .medium)).foregroundStyle(Theme.secondaryText)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .accessibilityIdentifier("filmlab.home.tour")
        let refusal = Group {
            if let refused, !store.sources.isEmpty {
                Text(L(shown: refused)).font(MacMetric.font(12)).foregroundStyle(Theme.danger)
                    .lineLimit(2)
            }
        }
        return VStack(alignment: .leading, spacing: MacMetric.pt(4)) {
            storageLine
            HStack(spacing: MacMetric.pt(14)) {
                ProModeSwitch(large: true)
                tour
                Spacer(minLength: MacMetric.pt(12))
                refusal
                FilmLabHomeLineView().layoutPriority(1)
            }
        }
        .padding(.top, MacMetric.pt(6))
        .overlay(alignment: .top) { Rectangle().fill(Theme.rule.opacity(0.6)).frame(height: 0.5) }
    }

    private func open(_ source: MacSource, _ store: any MacLibraryData) {
        if MacShellPath.develop(router.path) != nil { router.toLibrary() }
        home.hideHome()
        guard source.id != store.selectedSourceID else { return }
        Task { await store.select(source: source.id) }
    }

    private func openFolder(_ store: any MacLibraryData) {
        refused = nil
        FilmLabImport.shared.importPhotos(store: store, router: router)
    }
}

/// A project: its cover, its name, how many pictures and when it was last opened.
private struct ProjectCard: View {
    let source: MacSource
    let selected: Bool
    /// Photos are being dragged over it: dropped, they go into this project.
    var dropping = false
    let open: () -> Void
    let remove: () -> Void
    @State private var info: ProjectCovers.Info?
    @State private var hovering = false

    var body: some View {
        ZStack {
            Button(action: open) { Color.clear.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .accessibilityLabel(source.name + ", " + subtitle)
                .accessibilityIdentifier("filmlab.home.project")
            VStack(alignment: .leading, spacing: MacMetric.pt(8)) {
                cover
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(dropping ? Theme.accent : selected ? Theme.selectionFrame : Theme.wall,
                                      lineWidth: dropping ? 3 : selected ? 1.5 : 1))
                    .overlay {
                        if dropping {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.accent.opacity(0.18))
                                Label(L("Add to this project"), systemImage: "plus.circle.fill")
                                    .font(MacMetric.font(13, .semibold)).foregroundStyle(.white)
                                    .padding(.horizontal, MacMetric.pt(12)).frame(height: MacMetric.pt(30))
                                    .background(Capsule().fill(Color.black.opacity(0.65)))
                            }
                            .allowsHitTesting(false)
                        }
                    }
                    .shadow(color: .black.opacity(hovering || dropping ? 0.4 : 0.2), radius: hovering || dropping ? 14 : 6, y: hovering ? 6 : 2)
                    .scaleEffect(hovering || dropping ? 1.015 : 1)
                    .allowsHitTesting(false).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: MacMetric.pt(2)) {
                    HStack(spacing: MacMetric.pt(6)) {
                        Text(source.name).font(MacMetric.font(13.5, .semibold)).foregroundStyle(Theme.text).lineLimit(1)
                            .allowsHitTesting(false).accessibilityHidden(true)
                        FilmLabSourceTag(source: source).fixedSize()
                        Spacer(minLength: MacMetric.pt(6))
                        Text(whenText).font(MacMetric.font(11)).foregroundStyle(Theme.dim).lineLimit(1)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    Text(countText).font(MacMetric.font(11.5)).foregroundStyle(Theme.secondaryText).lineLimit(1)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .padding(.horizontal, MacMetric.pt(2))
            }
            .animation(.spring(duration: 0.3, bounce: 0.3), value: hovering)
            .animation(.spring(duration: 0.25, bounce: 0.3), value: dropping)
        }
        .accessibilityElement(children: .contain)
        .filmLabShredderCard(.grid(source.id))
        .onHover { hovering = $0 }
        .contextMenu {
            Button(L("Open")) { open() }
            if let url = source.url { Button(L("Show in Finder")) { UIApplication.shared.open(url) } }
            Divider()
            Button(L("Delete Project…"), role: .destructive) { remove() }
        }
        // Looked at again when photos were added to it (its count or its last look changes).
        .task(id: "\(source.path ?? "")|\(source.imageCount ?? -1)|\(source.syncedAt?.timeIntervalSince1970 ?? 0)|\(FilmLabSourceStatus.shared.isOffline(source))") {
            info = await ProjectCovers.shared.info(for: source)
        }
    }

    private var cover: some View {
        Rectangle().fill(Theme.card)
            .aspectRatio(3 / 2, contentMode: .fit)
            .overlay {
                if let image = info?.cover {
                    Image(uiImage: image).resizable().scaledToFill()
                        .opacity(FilmLabSourceStatus.shared.isOffline(source) ? 0.6 : 1)
                        .transition(.opacity.animation(.easeOut(duration: 0.35)))
                } else if info != nil {
                    Image(systemName: icon).font(.system(size: MacMetric.pt(28), weight: .light)).foregroundStyle(Theme.dim)
                }
                // Still being read: the card's own plain ground, as the library's cells wait and as 继续冲洗's cover
                // does (2026-12-26: this one span a wheel while that one showed an icon — two ways of waiting on one page).
            }
            .clipped()
            .overlay(alignment: .topLeading) {
                if source.kind != .folder {
                    Text(kindName).font(MacMetric.font(10, .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, MacMetric.pt(7)).frame(height: MacMetric.pt(18))
                        .background(Capsule().fill(.black.opacity(0.55)))
                        .padding(MacMetric.pt(8))
                }
            }
    }

    private var icon: String {
        switch source.kind {
        case .folder: "folder"
        case .catalog, .appLibrary: "books.vertical"
        case .session: "camera"
        case .captureOneCatalog, .captureOneSession: "circle.circle"
        }
    }

    private var kindName: String {
        switch source.kind {
        case .folder: L("Folder")
        case .catalog, .appLibrary: L("Catalog")
        case .session: L("Session")
        case .captureOneCatalog, .captureOneSession: "Capture One"
        }
    }

    private var countText: String {
        if let n = source.imageCount ?? info?.count { return L("\(n) pictures") }
        return kindName
    }

    private var whenText: String { HomeWhen.text(source) }

    private var subtitle: String { countText + " · " + whenText }
}

/// When a project was last opened, said the home page's way: never "in 0 seconds", under a minute is "now".
@MainActor
enum HomeWhen {
    static func text(_ source: MacSource) -> String {
        let now = Date()
        let when = min(source.openedAt ?? source.addedAt, now)
        let f = RelativeDateTimeFormatter()
        f.locale = Language.shared.current.locale
        f.unitsStyle = .full
        f.dateTimeStyle = .named
        return now.timeIntervalSince(when) < 60 ? f.localizedString(fromTimeInterval: 0) : f.localizedString(for: when, relativeTo: now)
    }
}

/// 继续冲洗: the project last opened, large, with its cover and the way back in (design A).
private struct HomeContinueCard: View {
    let source: MacSource
    let open: () -> Void
    @State private var info: ProjectCovers.Info?

    var body: some View {
        HStack(alignment: .top, spacing: MacMetric.pt(18)) {
            Button(action: open) {
                Rectangle().fill(Theme.card)
                    .overlay {
                        // As a project card's cover waits and arrives (`ProjectCard.cover`): the plain ground while it is
                        // read, the icon only for a project found to have no picture, the same fade in.
                        if let image = info?.cover {
                            Image(uiImage: image).resizable().scaledToFill()
                                .opacity(FilmLabSourceStatus.shared.isOffline(source) ? 0.6 : 1)
                                .transition(.opacity.animation(.easeOut(duration: 0.35)))
                        } else if info != nil {
                            Image(systemName: "photo.stack").font(.system(size: MacMetric.pt(26), weight: .light)).foregroundStyle(Theme.dim)
                        }
                    }
                    .frame(width: MacMetric.pt(250), height: MacMetric.pt(166))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScale())
            VStack(alignment: .leading, spacing: MacMetric.pt(6)) {
                // A label, not an action: the card's one accent is 打开 (PAGES.md §4.1).
                Text(L("Continue developing")).font(MacMetric.font(11.5, .semibold)).tracking(0.6).foregroundStyle(Theme.secondaryText)
                HStack(spacing: MacMetric.pt(6)) {
                    Text(source.name).font(MacMetric.font(24, .bold)).foregroundStyle(Theme.text).lineLimit(2)
                    FilmLabSourceTag(source: source).fixedSize()
                }
                Text(line).font(MacMetric.font(12.5)).foregroundStyle(Theme.secondaryText).lineLimit(2)
                Spacer(minLength: MacMetric.pt(10))
                HStack(spacing: MacMetric.pt(8)) {
                    Button(action: open) {
                        Text(L("Open")).font(MacMetric.font(12.5, .semibold)).foregroundStyle(Theme.onSelection)
                            .padding(.horizontal, MacMetric.pt(18)).frame(height: MacMetric.pt(30))
                            .background(RoundedRectangle(cornerRadius: MacMetric.pt(8), style: .continuous).fill(Theme.accent))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("filmlab.home.continue")
                    if let url = source.url {
                        Button { UIApplication.shared.open(url) } label: {
                            Text(L("Show in Finder")).font(MacMetric.font(12.5, .medium)).foregroundStyle(Theme.text)
                                .padding(.horizontal, MacMetric.pt(12)).frame(height: MacMetric.pt(30))
                                .background(RoundedRectangle(cornerRadius: MacMetric.pt(8), style: .continuous).fill(Theme.card))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.vertical, MacMetric.pt(4))
            Spacer(minLength: 0)
        }
        .padding(MacMetric.pt(16))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.rule, lineWidth: 1))
        .filmLabShredderCard(.featured(source.id))
        .task(id: "\(source.path ?? "")|\(source.imageCount ?? -1)|\(source.syncedAt?.timeIntervalSince1970 ?? 0)|\(FilmLabSourceStatus.shared.isOffline(source))") {
            info = await ProjectCovers.shared.info(for: source)
        }
        .accessibilityElement(children: .contain)
    }

    private var line: String {
        var parts: [String] = []
        if let n = source.imageCount ?? info?.count { parts.append(L("\(n) pictures")) }
        parts.append(L("Opened \(HomeWhen.text(source))"))
        return parts.joined(separator: " · ")
    }
}

/// A project's first picture and its count, found once a launch, off the main thread.
@MainActor
final class ProjectCovers {
    static let shared = ProjectCovers()
    struct Info { var cover: UIImage?; var count: Int? }
    private var known: [String: Info] = [:]

    nonisolated static var pictureExtensions: Set<String> { FilmLabCopier.pictureExtensions }

    /// Looked at again next time: photos were added to it.
    func forget(_ source: MacSource) { if let path = source.path { known[path] = nil } }

    func info(for source: MacSource) async -> Info {
        guard let path = source.path else { return Info() }
        if let i = known[path] { return i }
        let found = await Task.detached(priority: .utility) { Self.look(path) }.value
        // A folder that cannot be reached shows the cover kept from the last time it could (source7's thumbnails).
        var cover = found.cover.map { UIImage(cgImage: $0) }
        if let cover, let first = found.first {
            await FilmLabSourceThumbs.shared.rememberCover(cover, original: first, source: source.id)
        } else if cover == nil {
            cover = await FilmLabSourceThumbs.shared.cover(source.id)?.image
        }
        let info = Info(cover: cover, count: found.count)
        // Nothing found is not kept, so the next look reads the folder again (a drive that came back).
        if found.first != nil { known[path] = info }
        return info
    }

    private nonisolated static func look(_ path: String) -> (cover: CGImage?, count: Int?, first: URL?) {
        let root = URL(fileURLWithPath: path)
        let fm = FileManager.default
        guard let walk = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey],
                                       options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return (nil, nil, nil) }
        var first: URL?
        var count = 0
        for case let url as URL in walk {
            guard pictureExtensions.contains(url.pathExtension.lowercased()) else { continue }
            count += 1
            if first == nil || url.path.localizedStandardCompare(first!.path) == .orderedAscending { first = url }
            if count > 20_000 { break }
        }
        guard let first, let src = CGImageSourceCreateWithURL(first as CFURL, nil) else { return (nil, count == 0 ? nil : count, first) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 720,
        ]
        return (CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary), count, first)
    }
}

// MARK: - pieces

/// A button that sinks a little while pressed.
struct PressScale: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduce
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !FilmLabSpring.reduced(reduce) ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(FilmLabSpring.press(reduce: reduce), value: configuration.isPressed)
    }
}

/// The home page's ground: the window's, with two slow amber and teal glows.
struct HomeBackdrop: View {
    /// Design A (2026-11-24): the graphite ground with one still, faint warm light from the top, not two drifting glows
    /// (and no 20-a-second timeline redrawing the page under it).
    var body: some View {
        ZStack {
            Theme.background
            RadialGradient(colors: [Theme.accent.opacity(0.10), .clear], center: .top, startRadius: 0, endRadius: 620)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// FilmLab's mark drawn: a 6×6 frame of negative, amber base, a dark rebate and its edge print.
struct NegativeMark: View {
    let size: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
            .fill(Theme.rebate)
            .frame(width: size, height: size)
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.06, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0xE9A25A), Color(hex: 0xB8662E)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: size * 0.62, height: size * 0.62)
            }
            .overlay(alignment: .bottom) {
                HStack(spacing: size * 0.05) {
                    ForEach(0..<4, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 1).fill(Theme.edgeInk.opacity(0.85)).frame(width: size * 0.09, height: size * 0.04)
                    }
                }
                .padding(.bottom, size * 0.07)
            }
            .shadow(color: .black.opacity(0.3), radius: size * 0.1, y: size * 0.04)
            .accessibilityHidden(true)
    }
}

/// A strip of 120 film running sideways for ever: frames in warm and cool negatives.
struct FilmStripLoop: View {
    let height: CGFloat
    var speed: Double = 24
    private static let tints: [(UInt32, UInt32)] = [(0xD98B4A, 0x8A4A26), (0x6E8FA0, 0x2E4A5A), (0xE0B070, 0xA0603A),
                                                    (0x8FA27A, 0x46603C), (0xC9785A, 0x6A3A2C), (0x7A86B0, 0x3A4270)]

    var body: some View {
        let frame = height * 0.78
        let pitch = frame + height * 0.12
        TimelineView(.animation) { t in
            let x = (t.date.timeIntervalSinceReferenceDate * speed).truncatingRemainder(dividingBy: Double(pitch) * Double(Self.tints.count))
            GeometryReader { g in
                let n = Int(g.size.width / pitch) + Self.tints.count + 2
                HStack(spacing: height * 0.12) {
                    ForEach(0..<n, id: \.self) { i in
                        let c = Self.tints[i % Self.tints.count]
                        RoundedRectangle(cornerRadius: 3)
                            .fill(LinearGradient(colors: [Color(hex: c.0), Color(hex: c.1)], startPoint: .top, endPoint: .bottom))
                            .frame(width: frame, height: frame)
                    }
                }
                .offset(x: -CGFloat(x))
                .frame(height: g.size.height)
            }
        }
        .frame(height: height)
        .background(Theme.rebate)
        .overlay(alignment: .top) { edgeText }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
    }

    private var edgeText: some View {
        Text("FILMLAB  ◂ 1  ◂ 2  ◂ 3  ◂ 4  ◂ 5  ◂ 6  ◂ 7  ◂ 8  ◂ 9  ◂ 10  ◂ 11  ◂ 12")
            .font(.system(size: height * 0.07, weight: .bold, design: .monospaced))
            .foregroundStyle(Theme.edgeInk.opacity(0.8))
            .lineLimit(1).fixedSize()
            .padding(.top, height * 0.005)
    }
}
