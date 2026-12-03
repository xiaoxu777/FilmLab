//  FilmLabWelcome.swift — the tour FilmLab gives the first time it opens.
//
//  The owner, 2026-11-22: "第一次安装的时候要有动画来欢迎以及教怎么弄。类似于 cleanmymac". Five pages over the window, each
//  with a small moving drawing: a welcome, then 图库, 冲洗 and 导出 as the three steps of a roll, then 普通版 or
//  专业版 and the first folder. Skip ends it at any page; the home page's Show the Welcome Tour and Help › Welcome
//  Tour run it again. Seen once, it is not shown at launch again (`FilmLabHome.welcomedKey`).

import SwiftUI
import UIKit

/// A check's launch: `--filmlab-welcome PAGE` (0–5) opens the tour on that page, whether or not it was seen, and the
/// tour then saves nothing: not that it was seen, nor 普通 | 专业, nor where photos go or the photo folder (each is shown
/// chosen, not kept). `--filmlab-welcome-storage copy|inPlace` starts the last page on that choice.
@MainActor
enum WelcomeCheck {
    static let page: Int? = FilmLabOpeningCheck.value("--filmlab-welcome").flatMap { Int($0) }
    static var on: Bool { page != nil }
    static var storage: FilmLabImport.Mode? { FilmLabOpeningCheck.value("--filmlab-welcome-storage").flatMap(FilmLabImport.Mode.init(rawValue:)) }
    /// `--filmlab-welcome-turn <seconds>` turns a page every that long, up to the last, as clicks on Next would: a
    /// page reached by turning is not the same as one the check starts on.
    static var turnAfter: Double? { FilmLabOpeningCheck.value("--filmlab-welcome-turn").flatMap(Double.init) }
}

@MainActor
struct FilmLabWelcome: View {
    // Only the gift's handover holds the first drawing. The ordinary tour starts it on appearance as before.
    var firstArtReady = true
    var firstArtCalm = false
    var firstPageStaged = false
    var firstTitleHidden = false
    var firstTitleOpacity = 1.0
    var immersive = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(AppServices.self) private var model
    @Environment(AppRouter.self) private var router
    @State private var page = WelcomeCheck.page.map { min(max($0, 0), FilmLabWelcome.pages - 1) } ?? 0
    @State private var forward = true
    @State private var refused: String?
    @State private var calmPageVisible = FilmLabOpeningSnapshot.requested
    @State private var naturalGroup = CGSize.zero
    @State private var storageHeight: CGFloat = 0
    @State private var controlsHeight = MacMetric.pt(67)
    @State private var skipSize = CGSize.zero

    init(firstArtReady: Bool = true, firstArtCalm: Bool = false, firstPageStaged: Bool = false,
         firstTitleHidden: Bool = false, firstTitleOpacity: Double = 1, immersive: Bool = false) {
        self.firstArtReady = firstArtReady
        self.firstArtCalm = firstArtCalm
        self.firstPageStaged = firstPageStaged
        self.firstTitleHidden = firstTitleHidden
        self.firstTitleOpacity = firstTitleOpacity
        self.immersive = immersive
        _page = State(initialValue: FilmLabOpeningSnapshot.requested || (immersive && FilmLabOpening.shared.replaying) ? 0
                      : WelcomeCheck.page.map { min(max($0, 0), Self.pages - 1) } ?? 0)
    }

    static let pages = 6
    private var home: FilmLabHome { .shared }

    private var calm: Bool {
        reduceMotion || UIAccessibility.isReduceMotionEnabled || FilmLabOpeningCheck.contains("--filmlab-reduce-motion")
    }

    private struct RevealKey: Equatable {
        let page: Int
        let calm: Bool
    }

    @ViewBuilder var body: some View {
        // MainWindowLayout keeps its cover mounted; only the surface's instance can draw during a lease.
        if FilmLabOpeningSnapshot.requested {
            immersiveGroup()
        } else if immersive || (!FilmLabOpening.shared.active && !FilmLabWhatsNew.shared.replayPending) {
            Group {
                if immersive { immersiveTour }
                else { windowedTour }
            }
            .task {
                guard let seconds = WelcomeCheck.turnAfter else { return }
                while page < Self.pages - 1 {
                    try? await Task.sleep(for: .seconds(seconds))
                    if Task.isCancelled { return }
                    go(page + 1)
                }
            }
            .task(id: RevealKey(page: page, calm: calm)) {
                guard calm else { return }
                calmPageVisible = false
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.3)) { calmPageVisible = true }
            }
            .accessibilityIdentifier("filmlab.welcome")
        }
    }

    // The windowed tour retains its original layout and control rail.
    private var windowedTour: some View {
        ZStack {
            if !immersive {
                HomeBackdrop()
                Color.black.opacity(0.18).ignoresSafeArea()
            }
            VStack(spacing: 0) {
                skipRow
                VStack(spacing: 0) {
                    Spacer(minLength: MacMetric.pt(10))
                    ZStack {
                        content(page)
                            // Snap the pages' own scale/offset entrances under Reduce Motion. The
                            // containing page still crossfades, including its initial surface reveal.
                            .transaction { if calm { $0.animation = nil; $0.disablesAnimations = true } }
                            // Descendants settle at their final geometry behind an opacity-only
                            // entrance. Do not interpolate their scale/offset springs in calm mode.
                            .opacity(!calm || calmPageVisible ? 1 : 0)
                            .id(page)
                            .transition(calm ? .opacity : .asymmetric(
                                insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                                removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
                    }
                    .frame(maxWidth: MacMetric.pt(720))
                    // Mask only the sides; the art's light is allowed above and below its column.
                    .mask {
                        LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.05),
                                               .init(color: .black, location: 0.95), .init(color: .clear, location: 1)],
                                       startPoint: .leading, endPoint: .trailing)
                            .padding(.vertical, -MacMetric.pt(400))
                    }
                    Spacer(minLength: MacMetric.pt(10))
                    controls
                        .padding(.horizontal, MacMetric.pt(28)).padding(.bottom, MacMetric.pt(26))
                }
                .frame(maxWidth: immersive ? MacMetric.pt(900) : .infinity)
                .frame(maxWidth: .infinity)
            }
        }
    }

    /// All dimensions here are scene points converted by MacMetric, without InterfaceScale's
    /// additional page multiplier. The outer scale therefore means exactly Mac points on screen.
    private var immersiveTour: some View {
        GeometryReader { surface in
            let real = CGSize(width: surface.size.width * MacMetric.scale,
                              height: surface.size.height * MacMetric.scale)
            let normal = FilmLabOpening.shared.normalSize
            let tall = page == Self.pages - 1   // the storage page shows all its rows; the main window is its only height limit
            let room = FilmLabOpeningLayout.limits(real: real, normal: normal, screen: FilmLabOpeningLayout.fakeScreen ?? real, report: false, tall: tall)
            let layout = FilmLabOpeningLayout.metrics(real: real, natural: naturalGroup, normal: normal, tall: tall)
            let unit = MacMetric.scale
            ZStack(alignment: .topTrailing) {
                immersiveGroup()
                    .background {
                        GeometryReader { group in
                            Color.clear.onChange(of: group.size, initial: true) { _, size in
                                // Store the measured *unscaled* group in AppKit points, including controls.
                                naturalGroup = CGSize(width: size.width * MacMetric.scale, height: size.height * MacMetric.scale)
                            }
                        }
                    }
                    .environment(\.displayScale, displayScale * max(0.01, layout.scale))
                    // A new translation or page can lay out before its measurement reaches
                    // @State. Limit that first painted frame too; the steady correction is 1.
                    .visualEffect { effect, group in
                        let drawnWidth = group.size.width * unit * layout.scale
                        let drawnHeight = group.size.height * unit * layout.scale
                        return effect.scaleEffect(min(1, room.width / max(1, drawnWidth), room.height / max(1, drawnHeight)))
                    }
                    .scaleEffect(layout.scale, anchor: .center)
                    .position(x: surface.size.width / 2, y: surface.size.height / 2)

                Button { finishWelcome() } label: {
                    Text(L("Skip"))
                        .font(MacMetric.font(15, .medium)).foregroundStyle(Theme.text.opacity(0.7))
                        .frame(minWidth: 32 / MacMetric.scale, minHeight: 32 / MacMetric.scale)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.escape, modifiers: [])
                    .accessibilityIdentifier("filmlab.welcome.skip")
                    .background {
                        GeometryReader { skip in
                            Color.clear.onChange(of: skip.size, initial: true) { _, size in
                                skipSize = CGSize(width: size.width * MacMetric.scale, height: size.height * MacMetric.scale)
                            }
                        }
                    }
                    .padding(.top, 44 / MacMetric.scale).padding(.trailing, 44 / MacMetric.scale)
            }
            .frame(width: surface.size.width, height: surface.size.height)
            .onChange(of: naturalGroup, initial: true) { _, _ in reportLayout(real: real) }
            .onChange(of: real) { _, _ in reportLayout(real: real) }
            .onChange(of: skipSize) { _, _ in reportLayout(real: real) }
            .onChange(of: page) { _, _ in reportLayout(real: real) }
            .onChange(of: storageHeight) { _, _ in reportLayout(real: real) }
        }
    }

    // No scrolling on any page: the storage page keeps its whole height and the card's scale shrinks to fit the
    // main window instead (FilmLabOpeningLayout.metrics, tall). Its height is measured for the layout report.
    // It is not wrapped in a scroll view: one with no measured height yet laid the arriving page out thousands of
    // points tall, so the card blinked out and jumped as the page was turned to.
    @ViewBuilder private var immersiveContent: some View {
        if page == Self.pages - 1 {
            content(page)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { storageHeight = $0 }
        } else {
            content(page)
        }
    }

    private func immersiveGroup() -> some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                immersiveContent
                    .transaction { if calm { $0.animation = nil; $0.disablesAnimations = true } }
                    .opacity(!calm || calmPageVisible ? 1 : 0)
                    .id(page)
                    .transition(calm ? .opacity : .asymmetric(
                        insertion: .move(edge: forward ? .trailing : .leading).combined(with: .opacity),
                        removal: .move(edge: forward ? .leading : .trailing).combined(with: .opacity)))
            }
            .frame(width: MacMetric.pt(620))
            .frame(minHeight: MacMetric.pt(250), alignment: .bottom)
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.05),
                                       .init(color: .black, location: 0.95), .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
                    .padding(.vertical, -MacMetric.pt(400))
            }
            controls
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsHeight = $0 }
        }
        .frame(width: FilmLabOpeningLayout.cardWidth / MacMetric.scale)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func reportLayout(real: CGSize) {
        guard naturalGroup.height > 0, skipSize.width > 0 else { return }
        FilmLabOpeningLayout.report(real: real, natural: naturalGroup, skip: skipSize, page: page,
                                    storageBody: page == Self.pages - 1 ? storageHeight * MacMetric.scale : nil,
                                    controls: controlsHeight * MacMetric.scale)
    }

    private var skipRow: some View {
        HStack {
            Spacer()
            if immersive || page < Self.pages - 1 {
                Button(L("Skip")) { finishWelcome() }
                    .buttonStyle(.plain)
                    .font(MacMetric.font(12.5, .medium)).foregroundStyle(Theme.dim)
                    .keyboardShortcut(.escape, modifiers: [])
                    .accessibilityIdentifier("filmlab.welcome.skip")
            }
        }
        .frame(height: MacMetric.pt(24))
        .padding(.horizontal, MacMetric.pt(28)).padding(.top, MacMetric.pt(18))
    }

    // MARK: pages

    @ViewBuilder private func content(_ i: Int) -> some View {
        switch i {
        case 0:
            WelcomePage(art: AnyView(WelcomeArt(ready: firstArtReady, calm: firstArtCalm || calm)),
                        eyebrow: nil,
                        title: L("Welcome to FilmLab"),
                        text: L("Turn your raw photos into real film. Three steps."),
                        staged: firstPageStaged, ready: firstArtReady, hideTitle: firstTitleHidden,
                        handwrittenTitle: FilmLabGreeting.name != nil, titleOpacity: firstTitleOpacity, immersive: immersive)
                .transaction { if firstArtCalm { $0.disablesAnimations = true } }
        case 1:
            WelcomePage(art: AnyView(LibraryArt()),
                        eyebrow: L("Step 1 · Library"),
                        title: L("Bring in your photos"),
                        text: L("Insert the card and press Import Photos. Click a photo to start."), immersive: immersive)
        case 2:
            WelcomePage(art: AnyView(DevelopArt()),
                        eyebrow: L("Step 2 · Develop"),
                        title: L("Pick a film look"),
                        text: L("Choose a film you like, then adjust exposure and colour temperature from there."), immersive: immersive)
        case 3:
            WelcomePage(art: AnyView(ExportArt()),
                        eyebrow: L("Step 3 · Export"),
                        title: L("Save the finished photos"),
                        text: L("Choose a folder and press Export to save JPEGs. Originals are never changed."), immersive: immersive)
        case 4:
            ChooseModePage(refused: nil, compact: immersive)
        default:
            WelcomeStoragePage(refused: refused)
        }
    }

    @ViewBuilder private var controls: some View {
        if immersive {
            VStack(spacing: 0) {
                pageDots.padding(.top, FilmLabOpeningLayout.dotsInset / MacMetric.scale)
                HStack(spacing: MacMetric.pt(14)) {
                    if page > 0 && page < Self.pages - 1 { backButton }
                    advanceButtons
                }
                .fixedSize()
                .padding(.top, FilmLabOpeningLayout.buttonsInset / MacMetric.scale)
            }
        } else {
            HStack(spacing: MacMetric.pt(14)) {
                if page > 0 {
                    backButton
                } else {
                    Color.clear.frame(width: MacMetric.pt(80), height: MacMetric.pt(36))
                }
                Spacer()
                HStack(spacing: MacMetric.pt(7)) {
                    ForEach(0..<Self.pages, id: \.self) { i in
                        Capsule().fill(i == page ? Theme.accent : Theme.rule)
                            .frame(width: MacMetric.pt(i == page ? 20 : 7), height: MacMetric.pt(7))
                            .onTapGesture { go(i) }
                    }
                }
                .animation(calm ? nil : .spring(duration: 0.35), value: page)
                Spacer()
                advanceButtons
            }
        }
    }

    private var backButton: some View {
        Button { go(page - 1) } label: {
            Text(L("Back")).font(MacMetric.font(13, .semibold)).foregroundStyle(Theme.text)
                .padding(.horizontal, MacMetric.pt(18)).frame(height: MacMetric.pt(36))
                .background(RoundedRectangle(cornerRadius: MacMetric.pt(8), style: .continuous).fill(Theme.card)).contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
    }

    @ViewBuilder private var advanceButtons: some View {
        if page < Self.pages - 1 {
            Button { go(page + 1) } label: {
                Text(page == 0 ? L("Get Started") : L("Next")).font(MacMetric.font(13, .semibold))
                    .foregroundStyle(Theme.onSelection)
                    .padding(.horizontal, MacMetric.pt(22)).frame(height: MacMetric.pt(36))
                    .background(RoundedRectangle(cornerRadius: MacMetric.pt(8), style: .continuous).fill(Theme.accent))
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressScale())
            .keyboardShortcut(.return, modifiers: [])
            .accessibilityIdentifier("filmlab.welcome.next")
        } else {
            HStack(spacing: MacMetric.pt(10)) {
                Button { finishWelcome() } label: {
                    Text(L("Later")).font(MacMetric.font(13, .semibold)).foregroundStyle(Theme.text)
                        .padding(.horizontal, MacMetric.pt(18)).frame(height: MacMetric.pt(36))
                        .background(RoundedRectangle(cornerRadius: MacMetric.pt(8), style: .continuous).fill(Theme.card)).contentShape(Rectangle())
                }
                .buttonStyle(PressScale())
                .keyboardShortcut(.escape, modifiers: [])
                Button { openFolder() } label: {
                    Text(L("Import Photos…")).font(MacMetric.font(13, .semibold))
                        .foregroundStyle(Theme.onSelection)
                        .padding(.horizontal, MacMetric.pt(22)).frame(height: MacMetric.pt(36))
                        .background(RoundedRectangle(cornerRadius: MacMetric.pt(8), style: .continuous).fill(Theme.accent))
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressScale())
                .keyboardShortcut(.return, modifiers: [])
                .accessibilityIdentifier("filmlab.welcome.open")
            }
        }
    }

    private var pageDots: some View {
        HStack(spacing: MacMetric.pt(7)) {
            ForEach(0..<Self.pages, id: \.self) { i in
                Capsule().fill(i == page ? Theme.accent : Theme.rule)
                    .frame(width: MacMetric.pt(i == page ? 20 : 7), height: MacMetric.pt(7))
                    .onTapGesture { go(i) }
            }
        }
        .animation(calm ? nil : .spring(duration: 0.35), value: page)
    }

    private func go(_ next: Int) {
        guard next != page, (0..<Self.pages).contains(next) else { return }
        forward = next > page
        withAnimation(calm ? .easeInOut(duration: 0.3) : .spring(duration: 0.5, bounce: 0.15)) { page = next }
    }

    private func finishWelcome() {
        if FilmLabOpening.shared.active { FilmLabOpening.shared.leave() }
        else { home.finishWelcome() }
    }

    /// Finder's panel must wait until the lease is completely restored, including its normal level.
    private func openFolder() {
        refused = nil
        if FilmLabOpening.shared.active {
            FilmLabOpening.shared.leave {
                FilmLabImport.shared.importPhotos(store: MacLibraryUI.store(model), router: router)
            }
        } else {
            home.finishWelcome()
            FilmLabImport.shared.importPhotos(store: MacLibraryUI.store(model), router: router)
        }
    }
}

/// A page: its drawing, the step's small name, a title and a paragraph, each coming in a moment after the last.
private struct WelcomePage: View {
    let art: AnyView
    let eyebrow: String?
    let title: String
    let text: String
    var staged = false
    var ready = true
    var hideTitle = false
    var handwrittenTitle = false
    var titleOpacity = 1.0
    var immersive = false
    @State private var shown = FilmLabOpeningSnapshot.requested

    var body: some View {
        VStack(spacing: MacMetric.pt(immersive ? 8 : 14)) {
            art
                .scaleEffect(immersive ? 0.76 : 1)
                .frame(height: MacMetric.pt(immersive ? 166 : 250))
                .frame(maxWidth: .infinity)
                .scaleEffect(shown ? 1 : 0.92)
                .opacity(shown ? 1 : 0)
            if immersive {
                Group {
                    if let eyebrow {
                        Text(eyebrow.uppercased()).font(MacMetric.font(11, .bold)).tracking(1.2).foregroundStyle(Theme.accent)
                            .opacity(shown ? 1 : 0).offset(y: shown ? 0 : 8)
                    }
                }
                .frame(height: MacMetric.pt(eyebrow == nil ? 0 : 18))
            } else if let eyebrow {
                Text(eyebrow.uppercased()).font(MacMetric.font(11, .bold)).tracking(1.2).foregroundStyle(Theme.accent)
                    .opacity(shown ? 1 : 0).offset(y: shown ? 0 : 8)
                    .padding(.top, MacMetric.pt(10))
            }
            Group {
                if handwrittenTitle {
                    FilmLabGreetingTitle(title: title)
                } else {
                    Text(title).font(MacMetric.font(28, .bold)).foregroundStyle(Theme.text)
                        .multilineTextAlignment(.center)
                        .modifier(FilmLabGreetingTitleProbe(enabled: staged))
                }
            }
                .opacity(hideTitle ? 0 : shown ? titleOpacity : 0).offset(y: shown ? 0 : 10)
                .padding(.top, !immersive && eyebrow == nil ? MacMetric.pt(14) : 0)
            Text(text).font(MacMetric.font(14)).foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center).lineSpacing(3)
                .frame(maxWidth: MacMetric.pt(520))
                .fixedSize(horizontal: false, vertical: true)
                .opacity(shown ? 1 : 0).offset(y: shown ? 0 : 12)
        }
        .padding(.horizontal, MacMetric.pt(24))
        .onAppear {
            if staged {
                // The windowless gift supplies the page's fade. Keep its layout ready for that fade;
                // WelcomeArt's separate gate still holds its spring and loop until the page is visible.
                shown = true
            } else if ready {
                withAnimation(.spring(duration: 0.7, bounce: 0.2).delay(0.08)) { shown = true }
            }
        }
        .onChange(of: ready) { _, ready in
            if ready && !shown {
                withAnimation(.spring(duration: 0.7, bounce: 0.2).delay(0.08)) { shown = true }
            }
        }
    }
}

/// The last page: 普通版 or 专业版, as two cards; the first folder is the button under them.
private struct ChooseModePage: View {
    let refused: String?
    let compact: Bool
    @State private var shown = false
    /// A check's tour shows the choice without saving it (`WelcomeCheck`).
    @State private var checkPro = ProMode.shared.on

    var body: some View {
        VStack(spacing: MacMetric.pt(compact ? 7 : 14)) {
            Text(L("Simple or Pro?")).font(MacMetric.font(28, .bold)).foregroundStyle(Theme.text)
                .multilineTextAlignment(.center)
            Text(L("Switch any time, top right of the window."))
                .font(MacMetric.font(14)).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center)
            HStack(spacing: MacMetric.pt(18)) {
                card(pro: false, symbol: "sparkles", title: L("Simple"), who: L("Quick results"),
                     lines: [L("Quickly choose a film"), L("Brightness and warmth adjustments"), L("Add film grain"),
                             L("Add a film border"), L("Simple export")])
                // The Pro card's first line leads into its list, so it has no dot (the owner, 2026-11-25).
                card(pro: true, symbol: "slider.horizontal.3", title: L("Pro"), who: L("Fine control"),
                     lead: L("Everything in Simple, plus:"),
                     lines: [L("Curves for the light and dark parts"), L("Glow around highlights"),
                             L("Local edits, like the sky or a face"), L("More formats, print colour settings")])
            }
            .padding(.top, MacMetric.pt(compact ? 3 : 16))
            if let refused {
                Text(L(shown: refused)).font(MacMetric.font(12)).foregroundStyle(Theme.danger)
            }
        }
        .padding(.horizontal, MacMetric.pt(24))
        .opacity(shown ? 1 : 0).scaleEffect(shown ? 1 : 0.96)
        .onAppear { withAnimation(.spring(duration: 0.6, bounce: 0.2)) { shown = true } }
    }

    private func card(pro: Bool, symbol: String, title: String, who: String, lead: String? = nil, lines: [String]) -> some View {
        let chosen = (WelcomeCheck.on ? checkPro : ProMode.shared.on) == pro
        return Button {
            if WelcomeCheck.on { withAnimation(.smooth(duration: 0.25)) { checkPro = pro } } else { FilmLabHome.shared.setPro(pro) }
        } label: {
            VStack(alignment: .leading, spacing: MacMetric.pt(compact ? 6 : 10)) {
                HStack {
                    Image(systemName: symbol).font(MacMetric.font(20, .semibold))
                        .foregroundStyle(chosen ? Theme.accent : Theme.secondaryText)
                    Spacer()
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .font(MacMetric.font(18)).foregroundStyle(chosen ? Theme.accent : Theme.dim)
                        .contentTransition(.symbolEffect(.replace))
                }
                VStack(alignment: .leading, spacing: MacMetric.pt(2)) {
                    Text(title).font(MacMetric.font(18, .bold)).foregroundStyle(Theme.text)
                    Text(who).font(MacMetric.font(compact ? 13 : 12, .medium)).foregroundStyle(chosen ? Theme.accent : Theme.dim)
                }
                VStack(alignment: .leading, spacing: MacMetric.pt(5)) {
                    if let lead {
                        Text(lead).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
                            .font(MacMetric.font(compact ? 13 : 12.5))
                    }
                    ForEach(lines, id: \.self) { line in
                        HStack(alignment: .firstTextBaseline, spacing: MacMetric.pt(6)) {
                            Text("·").foregroundStyle(Theme.dim)
                            Text(line).foregroundStyle(Theme.secondaryText).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(MacMetric.font(compact ? 13 : 12.5))
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(MacMetric.pt(compact ? 12 : 18))
            .frame(width: MacMetric.pt(270), height: MacMetric.pt(compact ? 211 : 250), alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.panel.opacity(0.92)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(chosen ? Theme.accent : Theme.wall, lineWidth: chosen ? 2 : 1))
            .shadow(color: chosen ? Theme.accent.opacity(0.25) : .black.opacity(0.2), radius: chosen ? 18 : 8, y: 4)
            .scaleEffect(chosen ? 1.03 : 1)
            .animation(.spring(duration: 0.35, bounce: 0.3), value: chosen)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressScale())
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier(pro ? "filmlab.welcome.pro" : "filmlab.welcome.simple")
    }
}

// MARK: - the drawings

/// Five film looks the drawings cycle through: a name and the picture's two tints.
let welcomeLooks: [(name: String, top: UInt32, bottom: UInt32)] = [
    ("Portra 400", 0xF2C9A0, 0x6C8A9A), ("Gold 200", 0xF5C36A, 0x8A6A3A), ("Ektar 100", 0xF08A5A, 0x2E6A8A),
    ("Vision3 250D", 0xD8B8A0, 0x4A6A70), ("Velvia 50", 0xF0A040, 0x1E5A7A),
]

/// A picture drawn: sky, a sun, two hills, in a look's two tints.
struct SceneSketch: View {
    let top: UInt32, bottom: UInt32
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack {
                LinearGradient(colors: [Color(hex: top), Color(hex: bottom)], startPoint: .top, endPoint: .bottom)
                Circle().fill(Color(hex: top).opacity(0.9)).frame(width: w * 0.22).blur(radius: 2)
                    .position(x: w * 0.7, y: h * 0.32)
                Path { p in
                    p.move(to: CGPoint(x: 0, y: h * 0.72))
                    p.addQuadCurve(to: CGPoint(x: w * 0.55, y: h * 0.66), control: CGPoint(x: w * 0.25, y: h * 0.5))
                    p.addQuadCurve(to: CGPoint(x: w, y: h * 0.7), control: CGPoint(x: w * 0.8, y: h * 0.58))
                    p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: 0, y: h)); p.closeSubpath()
                }
                .fill(Color(hex: bottom).opacity(0.85))
                Path { p in
                    p.move(to: CGPoint(x: 0, y: h * 0.85))
                    p.addQuadCurve(to: CGPoint(x: w, y: h * 0.8), control: CGPoint(x: w * 0.45, y: h * 0.7))
                    p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: 0, y: h)); p.closeSubpath()
                }
                .fill(Color.black.opacity(0.35))
            }
        }
    }
}

/// The welcome: the mark coming up out of the strip, with a slow glow.
private struct WelcomeArt: View {
    var ready = true
    var calm = false
    @State private var up = FilmLabOpeningSnapshot.requested
    var body: some View {
        ZStack {
            FilmStripLoop(height: MacMetric.pt(96), speed: ready && !calm ? 30 : 0)
                .mask(LinearGradient(colors: [.clear, .black, .black, .clear], startPoint: .leading, endPoint: .trailing))
                .opacity(0.75)
            Circle().fill(Theme.accent.opacity(0.35)).frame(width: MacMetric.pt(170)).blur(radius: 40)
                .scaleEffect(up ? 1.1 : 0.7)
                .animation(calm ? nil : .easeInOut(duration: 2.4).repeatForever(autoreverses: true), value: up)
            NegativeMark(size: MacMetric.pt(128))
                .rotationEffect(.degrees(up ? 0 : -14))
                .scaleEffect(up ? 1 : 0.5)
                .offset(y: up ? 0 : 40)
                .animation(calm ? nil : .spring(duration: 0.9, bounce: 0.4).delay(0.15), value: up)
        }
        .onAppear { if ready { up = true } }
        .onChange(of: ready) { _, ready in if ready { up = true } }
    }
}

/// 图库: a folder's pictures falling into the grid one by one, a pointer choosing one.
private struct LibraryArt: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now
    private var still: Bool { reduceMotion || FilmLabOpeningCheck.contains("--filmlab-reduce-motion") }

    private static let size = CGSize(width: 500, height: 176)
    private static let panel = CGPoint(x: 100, y: 88)
    private static let panelSize = CGSize(width: 180, height: 154)
    private static let photoSize = CGSize(width: 66, height: 46)
    private static let folderClick = CGPoint(x: 84, y: 44)
    private static let photoClick = CGPoint(x: 112, y: 104)
    private static let importClick = CGPoint(x: 150, y: 147)
    private static let clicks = [0.95, 1.9, 2.75]
    private static let launchAt = 3.05, stagger = 0.08, flight = 0.65
    private static let settle = 0.45, hold = 1.5, fade = 0.22
    private static let settledAt = launchAt + 11 * stagger + flight + settle
    private static let fadeAt = settledAt + hold
    private static let cycle = fadeAt + fade // 6.75 s; the reset happens only while invisible.
    /// A check's multiplier stretches every phase, including the hold; bad values leave normal timing.
    private static let slow: Double = {
        guard let n = FilmLabOpeningCheck.value("--filmlab-welcome-slow").flatMap(Double.init),
              n.isFinite, n > 0 else { return 1 }
        return n
    }()

    var body: some View {
        let k = MacMetric.pt(1)
        TimelineView(.animation(paused: still)) { tl in
            let s = still ? Self.settledAt : (max(tl.date.timeIntervalSince(start), 0) / Self.slow)
                .truncatingRemainder(dividingBy: Self.cycle)
            scene(s)
                .frame(width: Self.size.width, height: Self.size.height)
                .scaleEffect(k)
                .frame(width: Self.size.width * k, height: Self.size.height * k)
        }
        .onAppear { start = .now }
        .accessibilityHidden(true)
    }

    private func scene(_ s: Double) -> some View {
        let enter = WelcomeMotion.ease(.out, WelcomeMotion.phase(s, 0, 0.3))
        let out = 1 - WelcomeMotion.ease(.inOut, WelcomeMotion.phase(s, Self.fadeAt, Self.cycle))
        return ZStack {
            filePanel(s)
                .scaleEffect(0.94 + 0.06 * enter,
                             anchor: UnitPoint(x: Self.panel.x / Self.size.width, y: Self.panel.y / Self.size.height))
                .opacity(enter)
            ForEach(0..<12, id: \.self) { i in importedPhoto(i, s) }
            pointer(s)
        }
        .opacity(out)
    }

    // MARK: the file panel

    private func filePanel(_ s: Double) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Theme.panel)
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
                .frame(width: Self.panelSize.width, height: Self.panelSize.height)
                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                .position(Self.panel)
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { _ in Circle().fill(Theme.dim).frame(width: 4, height: 4) }
                Spacer()
                Text("RAW").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.secondaryText)
            }
            .frame(width: 156, height: 12)
            .position(x: 100, y: 24)
            ForEach(0..<5, id: \.self) { row in fileRow(row, s) }
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Theme.accent)
                .overlay {
                    Text(L("Import")).font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.onSelection).lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, 5)
                }
                .frame(width: 58, height: 19)
                .scaleEffect(1 - 0.1 * press(s, at: Self.clicks[2]))
                .position(Self.importClick)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private func fileRow(_ row: Int, _ s: Double) -> some View {
        let selectedAt = row == 0 ? Self.clicks[0] : row == 3 ? Self.clicks[1] : Self.cycle
        let selected = WelcomeMotion.ease(.out, WelcomeMotion.phase(s, selectedAt, selectedAt + 0.12))
        return HStack(spacing: 7) {
            if row == 0 {
                Image(systemName: "folder.fill").font(.system(size: 17)).foregroundStyle(Theme.accent)
                    .frame(width: 22, height: 16)
            } else {
                photo(row - 1).frame(width: 22, height: 16)
            }
            Text(row == 0 ? "DCIM" : "B000127\(row + 2).3FR")
                .font(.system(size: 10, weight: row == 0 ? .semibold : .medium, design: .monospaced))
                .foregroundStyle(Theme.text).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .frame(width: 160, height: 19)
        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.accent.opacity(0.26 * selected)))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.accent.opacity(0.5 * selected), lineWidth: 1))
        .position(x: 100, y: 44 + 20 * CGFloat(row))
    }

    // MARK: the photos

    @ViewBuilder private func importedPhoto(_ i: Int, _ s: Double) -> some View {
        let launch = Self.launchAt + Self.stagger * Double(i)
        if s >= launch {
            let f = WelcomeMotion.phase(s, launch, launch + Self.flight)
            let t = WelcomeMotion.ease(.inOut, f)
            let to = CGPoint(x: 237 + 74 * CGFloat(i % 4), y: 35 + 53 * CGFloat(i / 4))
            let from = CGPoint(x: 37, y: 64 + 20 * CGFloat(i % 4))
            let u = s - launch - Self.flight
            // Taper the spring to rest before the hold, rather than cutting off a live wobble at replay.
            let bob = WelcomeMotion.pop(u) * (1 - WelcomeMotion.ease(.inOut, WelcomeMotion.phase(u, 0.2, Self.settle)))
            photo(i)
                .frame(width: Self.photoSize.width, height: Self.photoSize.height)
                .shadow(color: .black.opacity(0.25), radius: 3 + 4 * sin(.pi * f), y: 2)
                .rotationEffect(.degrees(-5 * sin(.pi * t)))
                .scaleEffect(x: (1 / 3.0 + 2 / 3.0 * t) * (1 + 0.045 * bob),
                             y: (1 / 3.0 + 2 / 3.0 * t) * (1 - 0.035 * bob))
                .opacity(WelcomeMotion.phase(s, launch, launch + 0.1))
                .position(x: WelcomeMotion.lerp(from.x, to.x, t),
                          y: WelcomeMotion.lerp(from.y, to.y, t) - 14 * sin(.pi * t) + 2 * bob)
        }
    }

    private func photo(_ i: Int) -> some View {
        let look = welcomeLooks[i % welcomeLooks.count]
        return SceneSketch(top: look.top, bottom: look.bottom)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    // MARK: the pointer

    /// Each leg has zero speed at both ends. The small sideways arc keeps the cursor's path human.
    private func cursorPoint(_ s: Double) -> CGPoint {
        if s < 1.2 {
            return curve(from: CGPoint(x: 4, y: 143), to: Self.folderClick,
                         t: WelcomeMotion.phase(s, 0.32, 0.88), bend: 12)
        } else if s < 2.15 {
            return curve(from: Self.folderClick, to: Self.photoClick,
                         t: WelcomeMotion.phase(s, 1.2, 1.82), bend: -9)
        }
        return curve(from: Self.photoClick, to: Self.importClick,
                     t: WelcomeMotion.phase(s, 2.15, 2.68), bend: 9)
    }

    private func curve(from: CGPoint, to: CGPoint, t: Double, bend: CGFloat) -> CGPoint {
        let v = WelcomeMotion.ease(.inOut, t)
        return CGPoint(x: WelcomeMotion.lerp(from.x, to.x, v) + bend * CGFloat(sin(.pi * v)),
                       y: WelcomeMotion.lerp(from.y, to.y, v) - 4 * CGFloat(sin(.pi * v)))
    }

    /// A quick down-and-up with no discontinuity at either end, shared by the cursor and import button.
    private func press(_ s: Double, at t: Double) -> Double {
        sin(.pi * WelcomeMotion.ease(.inOut, WelcomeMotion.phase(s, t, t + 0.2)))
    }

    private func pointer(_ s: Double) -> some View {
        let point = cursorPoint(s)
        let down = Self.clicks.map { press(s, at: $0) }.max() ?? 0
        let visible = WelcomeMotion.phase(s, 0.32, 0.48) * (1 - WelcomeMotion.phase(s, 2.98, 3.22))
        let command = WelcomeMotion.phase(s, 1.72, 1.86) * (1 - WelcomeMotion.phase(s, 2.12, 2.26))
        return ZStack {
            ForEach(Self.clicks.indices, id: \.self) { i in
                let t = WelcomeMotion.phase(s, Self.clicks[i], Self.clicks[i] + 0.38)
                let click = i == 0 ? Self.folderClick : i == 1 ? Self.photoClick : Self.importClick
                Circle().strokeBorder(Theme.accent.opacity(0.7 * (1 - t)), lineWidth: 1.5)
                    .frame(width: 8 + 23 * t, height: 8 + 23 * t)
                    .opacity(WelcomeMotion.phase(s, Self.clicks[i], Self.clicks[i] + 0.04))
                    .position(click)
            }
            LibraryPointerShape()
                .fill(Color.white)
                .overlay(LibraryPointerShape().stroke(Color.black.opacity(0.9), style: StrokeStyle(lineWidth: 1.3, lineJoin: .round)))
                .frame(width: 17, height: 24)
                .scaleEffect(1 - 0.1 * down, anchor: .topLeading)
                .position(x: point.x + 8.5, y: point.y + 12)
                .opacity(visible)
            Text("⌘").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                .frame(width: 23, height: 21)
                .background(RoundedRectangle(cornerRadius: 4).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
                .position(x: point.x + 33, y: point.y + 9)
                .opacity(command * visible)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }
}

/// The tip is the top-left corner, so every click lands on the row or button rather than the cursor's centre.
private struct LibraryPointerShape: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY))
        for v in [CGPoint(x: 0.08, y: 0.8), CGPoint(x: 0.34, y: 0.61), CGPoint(x: 0.56, y: 1),
                  CGPoint(x: 0.78, y: 0.9), CGPoint(x: 0.56, y: 0.54), CGPoint(x: 1, y: 0.54)] {
            p.addLine(to: CGPoint(x: r.minX + v.x * r.width, y: r.minY + v.y * r.height))
        }
        p.closeSubpath()
        return p
    }
}

/// 冲洗: the picture changing film as the cards under it are chosen in turn, the exposure slider moving.
private struct DevelopArt: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.4)) { t in
            let s = t.date.timeIntervalSinceReferenceDate
            let pick = Int(s / 1.4) % welcomeLooks.count
            let look = welcomeLooks[pick]
            VStack(spacing: MacMetric.pt(12)) {
                SceneSketch(top: look.top, bottom: look.bottom)
                    .frame(width: MacMetric.pt(250), height: MacMetric.pt(150))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(alignment: .bottomLeading) {
                        Text(look.name).font(MacMetric.font(11, .bold)).foregroundStyle(.white)
                            .padding(.horizontal, MacMetric.pt(8)).frame(height: MacMetric.pt(20))
                            .background(Capsule().fill(.black.opacity(0.5))).padding(MacMetric.pt(8))
                            .contentTransition(.opacity)
                    }
                    .shadow(color: .black.opacity(0.35), radius: 12, y: 5)
                    .animation(.easeInOut(duration: 0.6), value: pick)
                HStack(spacing: MacMetric.pt(8)) {
                    ForEach(welcomeLooks.indices, id: \.self) { i in
                        SceneSketch(top: welcomeLooks[i].top, bottom: welcomeLooks[i].bottom)
                            .frame(width: MacMetric.pt(46), height: MacMetric.pt(32))
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Color.white, lineWidth: i == pick ? 2 : 0))
                            .scaleEffect(i == pick ? 1.12 : 1)
                            .animation(.spring(duration: 0.35, bounce: 0.4), value: pick)
                    }
                }
                SliderSketch(label: L("Brightness"), period: 3.2)
            }
        }
    }
}

/// A slider whose knob swings slowly from side to side.
private struct SliderSketch: View {
    let label: String
    let period: Double
    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { t in
            let v = 0.5 + 0.32 * sin(t.date.timeIntervalSinceReferenceDate * 2 * .pi / period)
            HStack(spacing: MacMetric.pt(10)) {
                Text(label).font(MacMetric.font(11, .medium)).foregroundStyle(Theme.dim).fixedSize()
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.card).frame(height: 4)
                        Capsule().fill(Theme.accent).frame(width: g.size.width * v, height: 4)
                        Circle().fill(Color.white).frame(width: 14, height: 14)
                            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                            .offset(x: g.size.width * v - 7)
                    }
                    .frame(height: g.size.height)
                }
                .frame(width: MacMetric.pt(170), height: 16)
            }
        }
    }
}
