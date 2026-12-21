//  FilmLabExportPurposePreview.swift — 预览效果: the picture as the place it is going to will show it.
//
//  The owner, 2026-11-25: "最好还能有个阅览图，比方说看看放在 ins 上看是什么效果，还有微博啥的。" With a social purpose
//  chosen in 普通版's 导出 (`FilmLabExportPurpose.swift`), 预览效果 lays this over the viewer: a phone-sized sketch of that
//  place's layout with the real picture in it — the page's own picture, so its film edge, date back and watermarks
//  are there as they will be in the file.
//
//  **It takes the viewer's place rather than standing beside it**: at the window's smallest (1059 × 768) the viewer is
//  about 660 × 650 pt, room for one phone and not for a picture and a phone.
//
//  **A sketch, and drawn as one**: grey discs for people, bars for names and words, line symbols for the buttons, the
//  place's name in plain text. No logo, no brand colour, no typeface or artwork of theirs. Each place has two views (the
//  post and how it sits among others) and its feed in the light or the dark.
//
//  What the place does to the picture's shape is the point: the window the picture is shown through is clamped as the
//  place clamps it (`FilmLabExportPurpose.fits`, the squares of a nine-grid, a 3:4 profile tile), the picture fills it
//  and what falls outside is cut, exactly as the line under the phone says. With 加白边 / 加黑边 chosen the picture is
//  shown on its chosen sheet, as its file will be.

import SwiftUI
import UIKit

/// Over the develop page's canvas: nothing unless 普通版's 导出 has 预览效果 on for a place with a feed.
struct FilmLabExportPurposePreview: View {
    let session: OpenFrameSession
    let frame: LibraryFrame
    /// 导出 is the page in front (`PadDevelopPage.exporting`). `FilmLabFinish.page` alone is not: it keeps 导出 (its
    /// default) under 冲洗 too.
    var front = true

    @Environment(AppServices.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var ui: FilmLabExportPurposeUI { .shared }
    @State private var displayed = FilmLabExportPreviewChoice(kind: .moments, second: false, dark: false, border: .none)
    @State private var previousChoice: FilmLabExportPreviewChoice?
    @State private var feedMix: CGFloat = 1
    @State private var feedRevision = 0
    @State private var retainedPixels: [LibraryFrame.ID: FilmLabExportPreviewPixels] = [:]
    // Share the open viewer across Reduce Motion's two poses, while outgoing platform feeds keep their own viewer.
    @State private var photoViewers: [String: LibraryFrame.ID] = [:]
    // Async checks and both phone poses must address the same live page, just as they already do the open viewer.
    @State private var photoPages = FilmLabExportPreviewPageSelection()
    @State private var mounted = false
    private var launchCheck: FilmLabExportPreviewLaunchCheck { .shared }
    @State private var moving = false
    @State private var travel = false
    @State private var progress: CGFloat = 0
    @State private var flight: FilmLabExportPreviewFlight?
    @State private var exitPose: FilmLabExportPreviewPose?
    @State private var slot: FilmLabExportPreviewSlot?
    @State private var focus: FilmLabExportPreviewFocus?
    @State private var focusIDs: [LibraryFrame.ID] = []
    @State private var zoom: CGFloat = 0
    @State private var near = false
    private var posePreference: FilmLabExportPreviewPosePreference { .shared }
    @State private var checkedBorder: FilmLabExportBorder?
    @State private var checkedPurpose: FilmLabExportPurpose.Kind?
    @State private var slowToggleTask: Task<Void, Never>?
    @State private var zoomTask: Task<Void, Never>?
    @State private var zoomingOut = false
    @State private var zoomSettled = false
    @State private var zoomRevision = 0
    @State private var leaveCheckFired = false
    @State private var area: CGSize = .zero
    @State private var revision = 0
    @State private var flightFrame: LibraryFrame.ID?
    @State private var coachArmed = false
    @State private var coachVisible = false

    private var coachPreference: FilmLabExportCoachPreference {
        FilmLabExportCoachPreference(defaults: .standard, forced: CommandLine.arguments.contains("--filmlab-export-coach"))
    }
    // Normal use has exactly Export's selection. The check reads existing frames in the current browser order;
    // it never changes that selection, adopts a file, or asks the engine to develop another photograph.
    private var postIDs: [LibraryFrame.ID] {
        guard let count = FilmLabCheckArgs.value("--filmlab-export-preview-shots").flatMap(Int.init), count > 0 else {
            return MacDevelopExport.ids(current: frame.id, model: model)
        }
        let rows = FilmLabRollFilterState.shared.visibleRows(model.macLibrary, library: model.library).rows
        let ordered = rows.compactMap { $0.develop?.frameID }.filter { model.library.frame($0) != nil }
        let start = ordered.firstIndex(of: frame.id).map { $0 + 1 } ?? 0
        var result = [frame.id]
        var seen: Set<LibraryFrame.ID> = [frame.id]
        for id in ordered.dropFirst(start) + ordered.prefix(start) {
            guard result.count < count else { break }
            if seen.insert(id).inserted { result.append(id) }
        }
        return result
    }
    private var coachReady: Bool { wanted && mounted && !moving && !near && !photoOpen && coachArmed }

    private var choice: FilmLabExportPreviewChoice {
        FilmLabExportPreviewChoice(kind: checkedPurpose ?? ui.kind, second: ui.second, dark: ui.dark, border: checkedBorder ?? ui.border)
    }
    private var wanted: Bool {
        FeatureFlags.simpleWindow && FilmLabFinish.shared.page == .export
            && (ui.previewing || launchCheck.pending) && ui.purpose.isSocial
    }
    private var calm: Bool { reduceMotion || FilmLabExportPreviewMotion.calmCheck }
    private var curve: Animation {
        !travel ? FilmLabExportPreviewMotion.crossfade
            : wanted ? FilmLabExportPreviewMotion.move : FilmLabExportPreviewMotion.returning
    }
    private var nearCurve: Animation {
        calm ? FilmLabExportPreviewMotion.crossfade
            : zoomingOut ? FilmLabExportPreviewMotion.zoomOut : FilmLabExportPreviewMotion.near
    }
    private var detailsVisible: Bool { mounted && wanted }
    private var stageBuilt: Bool {
        FilmLabPerfSwitch.off("exportstage") || front || mounted || moving
    }
    private var photoOpen: Bool { photoViewers[displayed.screenID] != nil }
    private var captionsVisible: Bool { detailsVisible && !near && zoomSettled }
    private var settled: Bool { mounted && wanted && !moving }
    private var canToggleNear: Bool { settled && !photoOpen }
    private var leaveReady: Bool {
        settled && zoomSettled && zoomTask == nil && displayed == choice && previousChoice == nil && holdID == nil
    }
    private var openingNear: Bool { FilmLabCheckArgs.value("--filmlab-export-preview-near") != "off" }
    // Only this resting pose may start an automatic approach. Replacing its photo or feed starts a fresh hold.
    private var holdID: String? {
        guard settled, zoomSettled, zoomTask == nil, displayed == choice, previousChoice == nil, !near, !photoOpen,
              openingNear, !posePreference.manual else { return nil }
        return "\(frame.id)-\(displayed.id)"
    }
    private var borderWalkSeconds: Double? {
        guard let seconds = FilmLabCheckArgs.value("--filmlab-export-border-walk").flatMap(Double.init),
              seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }

    private var purposeWalkSeconds: Double? {
        guard let seconds = FilmLabCheckArgs.value("--filmlab-export-purpose-walk").flatMap(Double.init),
              seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }

    var body: some View {
        if FeatureFlags.simpleWindow {
            GeometryReader { viewport in
                ZStack {
                    // Opaque from the first travel frame: the real canvas stays mounted, but never shows a second photo.
                    // In Reduce Motion this same cover fades with the mock-up, giving a plain cross-fade instead.
                    Theme.well.opacity(mounted ? (travel ? 1 : Double(progress)) : 0)
                        .animation(travel ? nil : FilmLabExportPreviewMotion.crossfade, value: progress)
                    // Built while 导出 is in front (`front`), or the phone is still on its way out, so its slot is measured before
                    // the preview is asked for (`beginIfReady` waits on it, and a slot that arrives late begins it). Under
                    // 冲洗 and 个性化 it was in the tree with nothing drawn — the bar, the phone, a platform's whole feed —
                    // and laid out again at every step of a window resize (FilmLab, 2026-12-20, the M1 Max: Time Profiler
                    // found `FilmLabPurposeFeed` and `positionedPhone` in a 冲洗 resize; see `FilmLabResizeProbe`).
                    if stageBuilt { stage(displayed.purpose) }
                    // Keep this animatable leaf mounted even when it draws nothing. A return during the near spring
                    // then starts from the same presentation zoom as the phone, rather than the spring's target.
                    FilmLabExportPreviewMovingPhoto(flight: flight, pose: phonePose, progress: progress, zoom: zoom)
                        .animation(curve, value: progress)
                        .animation(moving ? curve : nearCurve, value: zoom)
                        .opacity(moving && travel ? 1 : 0)
                    if moving && travel {
                        Color.clear.allowsHitTesting(false).onAppear { drive(to: wanted) }
                    }
                }
                .frame(width: viewport.size.width, height: viewport.size.height, alignment: .topLeading)
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                area = size
                beginIfReady()
            }
            .allowsHitTesting(mounted && wanted)
            .accessibilityHidden(!mounted)
            // A purpose card's animation must not implicitly animate layout, mounting, or the handoff. Each moving
            // leaf reinstates its own opacity/transform animation, also below ShellContent's cleared transaction.
            .transaction { $0.animation = nil }
            .onAppear {
                launchCheck.restoreIfNeeded()
                if borderWalkSeconds != nil { checkedBorder = FilmLabExportBorder.none }
                previewToggleIfAsked()
            }
            .onChange(of: ui.previewing) { _, _ in launchCheck.restoreIfNeeded() }
            .simultaneousGesture(TapGesture().onEnded { dismissCoach() })
            .onChange(of: MacLibraryBrowser.shared.selection) { _, _ in
                if wanted { dismissCoach() }
            }
            .task(id: coachReady) {
                guard coachReady else { return }
                do { try await Task.sleep(for: .seconds(FilmLabExportPreviewMotion.coachDelay)) } catch { return }
                guard coachReady else { return }
                withAnimation(FilmLabExportPreviewMotion.crossfade) { coachVisible = true }
            }
            .task(id: wanted) {
                guard wanted else { return }
                await ui.chooseWalkIfAsked(model: model)
            }
            .task(id: settled) {
                guard settled, let seconds = borderWalkSeconds else { return }
                // A phone-only override: no setter on the persisted purpose UI, and no UserDefaults writes.
                let borders: [FilmLabExportBorder] = [.none, .white, .black]
                var index = 0
                checkedBorder = borders[index]
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                    guard settled else { return }
                    index = (index + 1) % borders.count
                    checkedBorder = borders[index]
                }
            }
            .task(id: settled) {
                guard settled, let seconds = purposeWalkSeconds else { return }
                let kinds: [FilmLabExportPurpose.Kind] = [.moments, .weibo, .instagram, .xiaohongshu]
                var index = kinds.firstIndex(of: choice.kind) ?? 0
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                    guard settled else { return }
                    index = (index + 1) % kinds.count
                    checkedPurpose = kinds[index] // preview-only: do not persist a check's platform choices
                }
            }
            .task(id: settled ? frame.id : nil) {
                completeLaunchPreviewIfReady()
                guard settled else { return }
                trace("arrived")
                await runPoseChecks()
            }
            .task(id: holdID) {
                guard let ticket = holdID else { return }
                trace("hold-start")
                do { try await Task.sleep(for: .seconds(FilmLabExportPreviewMotion.wholePhoneHold)) } catch { return }
                guard !Task.isCancelled, holdID == ticket else { return }
                near = true
                zoomingOut = false
                trace("auto-close")
                animateZoom(to: 1, animation: nearCurve)
            }
            .task(id: settled) {
                guard settled, let seconds = FilmLabExportPreviewMotion.deviceClickInterval else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                    guard !Task.isCancelled, settled else { return }
                    toggleNear(simulated: true)
                }
            }
            .onChange(of: displayed) { _, _ in trace("feed-changed") }
            .onChange(of: frame.id) { _, _ in trace("photo-changed") }
            .task(id: leaveReady) {
                guard leaveReady, !leaveCheckFired,
                      let seconds = FilmLabCheckArgs.value("--filmlab-export-leave").flatMap(Double.init),
                      seconds.isFinite, seconds >= 0 else { return }
                // The requested seconds are wall time AFTER the arrival/zoom completes, including under slow motion.
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                guard leaveReady, !Task.isCancelled, !leaveCheckFired else { return }
                leaveCheckFired = true
                // DevelopWorkspace.motion and publishShellBar's chooseSurface use exactly this transaction.
                withAnimation(FilmLabSpring.reduced(reduceMotion) ? nil : FilmLabSpring.slide(reduce: false)) {
                    FilmLabFinish.shared.page = .personalize
                }
            }
            .onChange(of: wanted, initial: true) { _, show in request(show) }
            .onChange(of: choice) { _, _ in
                guard !moving, choice.purpose.isSocial else { return }
                showChoice()
                beginIfReady()
            }
            .onDisappear {
                if mounted { trace("unmounted") }
                revision += 1
                feedRevision += 1; previousChoice = nil; feedMix = 1; retainedPixels.removeAll()
                photoViewers.removeAll(); photoPages.byScreen.removeAll(); photoPages.visibleIDs.removeAll()
                zoomRevision += 1; zoomSettled = false
                mounted = false; moving = false; travel = false; progress = 0; flight = nil; flightFrame = nil
                exitPose = nil
                near = false; zoom = 0; checkedBorder = nil; checkedPurpose = nil
                slowToggleTask?.cancel(); slowToggleTask = nil
                zoomTask?.cancel(); zoomTask = nil
                coachVisible = false; coachArmed = false
            }
        }
    }

    private func completeLaunchPreviewIfReady() {
        guard settled else { return }
        launchCheck.arrived()
    }

    private func trace(_ phase: String) {
        guard launchCheck.tracing else { return }
        let time = String(format: "%.3f", ProcessInfo.processInfo.systemUptime)
        let line = "[preview7] t=\(time) phase=\(phase) pose=\(near ? "close" : "whole") pinned=\(posePreference.manual) feed=\(displayed.id) frame=\(frame.id)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }

    private func runPoseChecks() async {
        guard !launchCheck.steps.isEmpty else { return }
        let start = launchCheck.firstArrival ?? ProcessInfo.processInfo.systemUptime
        launchCheck.firstArrival = start
        for step in launchCheck.steps where !launchCheck.performed.contains(step.action) {
            let remaining = start + step.seconds - ProcessInfo.processInfo.systemUptime
            if remaining > 0 {
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            }
            guard !Task.isCancelled, settled, launchCheck.performed.insert(step.action).inserted else { return }
            switch step.action {
            case .whole, .close:
                guard !photoOpen else { trace("click-skipped-photo-open"); continue }
                posePreference.manual = true
                selectPose(close: step.action == .close, simulated: true)
            case .platform:
                let next: FilmLabExportPurpose.Kind = choice.kind == .instagram ? .weibo : .instagram
                // An explicit launch purpose makes the real card selection non-persistent.
                if FilmLabCheckArgs.value("--filmlab-export-purpose").flatMap(FilmLabExportPurpose.Kind.init(rawValue:)) != nil {
                    ui.kind = next
                } else {
                    checkedPurpose = next
                }
            case .photo:
                guard !model.exporter.isExporting, let bar = MacShellBar.shared.develop,
                      bar.frameID == frame.id, model.library.frames.count > 1,
                      let index = model.library.frames.firstIndex(where: { $0.id == frame.id }) else {
                    trace("photo-switch-unavailable")
                    continue
                }
                trace("photo-switch-request")
                bar.open(model.library.frames[(index + 1) % model.library.frames.count].id)
            }
        }
    }

    private func previewToggleIfAsked() {
        guard FilmLabExportPreviewMotion.slow > 1 else { ui.previewToggleIfAsked(); return }
        guard slowToggleTask == nil,
              let wait = FilmLabCheckArgs.value("--filmlab-export-preview-toggle").flatMap(Double.init),
              wait.isFinite, wait >= 0 else { return }
        // The original two-second dwell ends before a 4x arrival + near spring can finish. Keep that check's
        // choices, but budget the complete new sequence here without editing the shared purpose controller.
        slowToggleTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(wait))
                if !ui.purpose.isSocial { ui.kind = .moments }
                ui.previewing = true
                let hold = FilmLabExportPreviewMotion.duration + FilmLabExportPreviewMotion.wholePhoneHold
                    + FilmLabExportPreviewMotion.zoomInResponse * 1.5
                try await Task.sleep(for: .seconds(hold))
                ui.previewing = false
                try await Task.sleep(for: .seconds(FilmLabExportPreviewMotion.photoDuration
                    + FilmLabExportPreviewMotion.returnDuration + FilmLabExportPreviewMotion.fade))
                ui.kind = .instagram
                ui.previewing = true
                try await Task.sleep(for: .seconds(hold))
                ui.second.toggle()
            } catch { return }
        }
    }

    private func shot(_ p: FilmLabExportPurpose, id: LibraryFrame.ID? = nil,
                      content: FilmLabExportPreviewChoice? = nil) -> FilmLabPurposeShot {
        let content = content ?? displayed
        let source = (id ?? postIDs.first).flatMap { model.library.frame($0) } ?? frame
        let open = source.id == frame.id ? session : model.openSession(source.id)
        let edit = open?.shownEdit ?? source.edit
        let aspect = CGFloat(max(0.05, DevelopedFrameView.shownAspect(frame: source, edit: edit, model: model,
                                                                      developed: open?.developed)))
        // The file's mark, as each sheet choice would make the file; on the paper it widens the border's bottom edge.
        var credit: [FilmLabExportBorder: FilmLabCreditMarkInput] = [:]
        for option in FilmLabExportBorder.allCases {
            credit[option] = FilmLabCreditMarkSettings.shared.overlay(source, edit: edit, recipe: p.recipe,
                                                                     platformPad: p.platformPad(option), model: model)
        }
        var shot = FilmLabPurposeShot(session: open, frame: source, aspect: aspect, sheet: sheet(p, aspect: aspect),
                                     border: content.border, footer: credit[content.border]?.footer ?? 0)
        shot.credit = credit
        // Request the final near rendition before arrival; a border or a zoom never shrinks this decode budget.
        shot.previewPoints = max(402, max(area.width, area.height))
        shot.reducesMotion = calm
        // A freshly mounted feed gets the same frozen/cache pixels as arrival, on its very first frame.
        shot.pixels = retainedPixels[source.id] ?? (flightFrame == source.id ? flight?.pixels : nil)
            ?? shot.cachedPixels(model: model)
        return shot
    }

    private func retainPostPixels() {
        var ids = Set(postIDs.prefix(9)); ids.insert(frame.id)
        if let slot { ids.insert(slot.frameID) }
        var kept = retainedPixels.filter { ids.contains($0.key) }
        for id in ids {
            if let pixels = shot(displayed.purpose, id: id).pixels { kept[id] = pixels }
        }
        retainedPixels = kept
    }

    private func installChoice() {
        guard displayed != choice else { return }
        guard mounted, displayed.screenID != choice.screenID else {
            withAnimation(mounted ? FilmLabExportPreviewMotion.crossfade : nil) { displayed = choice }
            return
        }
        retainPostPixels()
        feedRevision += 1
        // ForEach keeps the outgoing feed's identity and decoded images alive while the new feed mounts.
        withTransaction(Transaction(animation: nil)) {
            previousChoice = displayed
            displayed = choice
            feedMix = 0
        }
    }

    private func revealFeed(_ content: FilmLabExportPreviewChoice) {
        guard previousChoice != nil, content.screenID == displayed.screenID, feedMix == 0 else { return }
        let ticket = feedRevision
        withAnimation(FilmLabExportPreviewMotion.crossfade, completionCriteria: .removed) { feedMix = 1 } completion: {
            guard feedRevision == ticket else { return }
            previousChoice = nil
            photoViewers = photoViewers.filter { $0.key == displayed.screenID }
            photoPages.byScreen = photoPages.byScreen.filter { $0.key == displayed.screenID }
            photoPages.visibleIDs = photoPages.visibleIDs.filter { $0.key == displayed.screenID }
        }
    }

    private func dismissCoach(remember: Bool = true) {
        guard coachArmed else { return }
        coachArmed = false
        withAnimation(.easeOut(duration: FilmLabExportPreviewMotion.fade)) { coachVisible = false }
        if remember { coachPreference.dismiss() }
    }

    private func showChoice() {
        guard choice.purpose.isSocial else { return }
        if mounted, wanted, !calm, (near || zoomTask != nil), displayed.screenID != choice.screenID {
            // Keep the old feed/aim until the phone is whole. Cancelling only the task leaves SwiftUI's
            // presentation transform intact; the latest request retargets that same transform to zero.
            zoomTask?.cancel()
            near = false
            zoomingOut = true
            trace("platform-pullback")
            animateZoom(to: 0, animation: FilmLabExportPreviewMotion.zoomOut)
            zoomTask = Task { @MainActor in
                do {
                    try await Task.sleep(for: .seconds(FilmLabExportPreviewMotion.zoomOutDuration))
                    guard wanted, !Task.isCancelled else { return }
                    installChoice()
                    zoomTask = nil
                } catch { return }
            }
        } else if displayed != choice {
            installChoice()
        }
    }

    private func request(_ show: Bool) {
        zoomTask?.cancel(); zoomTask = nil
        if show {
            launchCheck.restoreIfNeeded()
            exitPose = nil
            coachArmed = coachPreference.shouldShow
            coachVisible = false
            if mounted {
                if moving { drive(to: true) }
                else { showChoice() }
            } else {
                near = false
                zoom = 0
                showChoice()
                beginIfReady()
            }
        } else if mounted {
            launchCheck.finish()
            exitPose = phonePose
            zoomRevision += 1; zoomSettled = false
            coachArmed = false
            withAnimation(.easeOut(duration: FilmLabExportPreviewMotion.fade)) { coachVisible = false }
            if moving { drive(to: false); return }
            // Capture the last resolved window NOW. No paging, scrolling, layout wait or camera retarget on leave.
            if !calm { flight = makeFlight(returning: true) ?? flight }
            travel = !calm && flight != nil
            moving = true
            if !travel { drive(to: false) }
        }
    }

    private func beginIfReady() {
        guard wanted, !mounted, displayed == choice, area.width > 0, area.height > 0 else { return }
        // At launch an initially transparent native ScrollView may not have published its anchor yet. Show it
        // with the existing plain-fade fallback instead of making visibility depend on that hidden first layout.
        guard slot?.choice == displayed.id || launchCheck.pending else { return }
        retainPostPixels()
        flight = makeFlight()
        travel = flight != nil
        mounted = true; moving = true
        // The copy first mounts at progress zero, then its onAppear starts the move. A cross-fade needs no copy;
        // the phone already has a stable place in the tree (its invisible slot was measured before the press).
        if !travel { drive(to: true) }
    }

    private func makeFlight(returning: Bool = false) -> FilmLabExportPreviewFlight? {
        guard !calm, let slot, returning || slot.choice == displayed.id else { return nil }
        // Return the canvas photograph (page 1 in the shots check) from the last visible window. The feed itself
        // stays untouched under the fast exit; switching its page first would move its anchors and delay departure.
        let shot = shot(displayed.purpose, id: returning ? frame.id : slot.frameID)
        // Arrival must match the canvas. Departure deliberately uses its photo without resetting the feed's page.
        guard shot.frame.id == frame.id else { return nil }
        guard let pixels = shot.cachedPixels(model: model) else { return nil } // no decode just for a transition
        flightFrame = shot.frame.id
        let scale = phoneScale(in: area)
        guard scale > 0, slot.rect.width > 0, slot.rect.height > 0 else { return nil }
        let end = CGRect(x: (area.width - FilmLabPhoneMetrics.width * scale) / 2
                            + (FilmLabPhoneMetrics.bezel + slot.rect.minX) * scale,
                         y: Self.barHeight + 12 + (FilmLabPhoneMetrics.bezel + slot.rect.minY) * scale,
                         width: slot.rect.width * scale, height: slot.rect.height * scale)
        return FilmLabExportPreviewFlight(pixels: pixels, area: area,
                                          start: FilmLabExportPreviewMotion.viewerRect(in: area, aspect: shot.aspect, rounded: !shot.hasFrameBorder),
                                          end: end, shot: shot, radius: slot.radius * scale,
                                          bottomRadius: slot.bottomRadius * scale, screenScale: scale)
    }

    private func drive(to show: Bool) {
        revision += 1
        let ticket = revision
        // Retarget the same scalar and the same copy. SwiftUI starts at its presentation value on reversal.
        withAnimation(curve, completionCriteria: .removed) {
            progress = show ? 1 : 0
        } completion: {
            guard revision == ticket, wanted == show else { return }
            moving = false
            if show {
                zoomSettled = true
            } else {
                mounted = false; near = false; zoom = 0; flight = nil; flightFrame = nil
                exitPose = nil
                retainedPixels.removeAll(); feedRevision += 1; previousChoice = nil; feedMix = 1
                photoViewers.removeAll(); photoPages.byScreen.removeAll(); photoPages.visibleIDs.removeAll()
            }
            travel = false
            showChoice()
        }
    }

    private static let barHeight: CGFloat = 42 // 28 pt controls + 14 pt top padding
    private func phoneScale(in size: CGSize) -> CGFloat {
        max(0, min((size.width - 24) / FilmLabPhoneMetrics.width,
                   (size.height - Self.barHeight - Self.notesHeight - Self.coachHeight - 24) / FilmLabPhoneMetrics.height))
    }

    private var phonePose: FilmLabExportPreviewPose {
        if let exitPose, !wanted { return exitPose }
        let scale = phoneScale(in: area)
        let whole = CGRect(x: (area.width - FilmLabPhoneMetrics.width * scale) / 2,
                           y: Self.barHeight + 12, width: FilmLabPhoneMetrics.width * scale,
                           height: FilmLabPhoneMetrics.height * scale)
        let viewport = CGRect(x: 0, y: Self.barHeight, width: max(1, area.width),
                              height: max(1, area.height - Self.barHeight))
        return FilmLabExportPreviewPose(whole: whole, focus: focus?.rect, viewport: viewport, fittingSize: area)
    }

    private func toggleNear(simulated: Bool = false) {
        guard canToggleNear else { return }
        posePreference.manual = true
        selectPose(close: !near, simulated: simulated)
    }

    private func selectPose(close: Bool, simulated: Bool = false, openingPhoto: Bool = false) {
        dismissCoach(remember: !simulated)
        if let task = zoomTask {
            task.cancel()
            zoomTask = nil
            installChoice()
        }
        near = close
        zoomingOut = openingPhoto
        trace(close ? "click-close" : "click-whole")
        let target: CGFloat = close ? 1 : 0
        if zoom != target { animateZoom(to: target, animation: nearCurve) }
    }

    private func photoViewer(for screen: String) -> Binding<LibraryFrame.ID?> {
        Binding(get: { photoViewers[screen] }, set: { photoViewers[screen] = $0 })
    }

    private func animateZoom(to value: CGFloat, animation: Animation) {
        zoomRevision += 1
        let ticket = zoomRevision
        zoomSettled = false
        withAnimation(animation, completionCriteria: .removed) { zoom = value } completion: {
            guard zoomRevision == ticket, mounted, wanted else { return }
            zoomSettled = true
            trace("zoom-settled")
        }
    }

    private func stage(_ p: FilmLabExportPurpose) -> some View {
        @Bindable var ui = ui
        let content = displayed
        let shot = shot(p)
        let aspect = shot.aspect
        // The bar: which view, the feed light or dark, back to the photo.
        let bar = HStack(spacing: 10) {
            SegmentedSwitch(options: [false, true], selection: $ui.second, title: { viewTitle(p, second: $0) },
                            segmentWidth: 68, height: 28, track: Theme.card, size: 12.5)
                .accessibilityIdentifier("filmlab.export.preview.view")
            Spacer(minLength: 4)
            SegmentedSwitch(options: [false, true], selection: $ui.dark, title: { $0 ? L("Dark feed") : L("Light feed") },
                            segmentWidth: 46, height: 28, track: Theme.card, size: 12.5)
                .accessibilityIdentifier("filmlab.export.preview.dark")
            Button {
                launchCheck.finish()
                ui.previewing = false
            } label: {
                Label(L("Back to the Photo"), systemImage: "xmark").font(Theme.Font.ui(12.5, .semibold)).foregroundStyle(Theme.text)
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityIdentifier("filmlab.export.preview.close")
        }
        return VStack(spacing: 0) {
            bar.padding(.horizontal, 14).padding(.top, 14)
                .opacity(detailsVisible ? 1 : 0)
                .animation(FilmLabExportPreviewMotion.crossfade.delay(detailsVisible && !calm ? 0.1 * FilmLabExportPreviewMotion.slow : 0),
                           value: detailsVisible)
            GeometryReader { room in
                let pose = phonePose
                let rect = photoOpen ? pose.whole : pose.rect(at: zoom)
                ZStack(alignment: .top) {
                    ZStack(alignment: .topLeading) {
                        if calm {
                            // Two fully drawn poses, plain opacity only. Keep both decodes alive through the fade.
                            positionedPhone(content: content, rect: pose.whole)
                                .allowsHitTesting(!near)
                                .opacity(near ? 0 : 1)
                                .animation(FilmLabExportPreviewMotion.crossfade, value: near)
                            // Only the whole pose publishes geometry. Two scaled copies resolving anchors back
                            // into shared focus can alternate subpixel values and never finish the first layout.
                            positionedPhone(content: content, rect: pose.near, measuresGeometry: false)
                                .allowsHitTesting(near)
                                .opacity(near ? 1 : 0)
                                .animation(FilmLabExportPreviewMotion.crossfade, value: near)
                        } else {
                            positionedPhone(content: content, rect: rect)
                                .animation(moving ? curve : nearCurve, value: zoom)
                                .animation(nearCurve, value: photoOpen)
                                .animation(nearCurve, value: focus)
                        }
                    }
                    .frame(width: room.size.width,
                           height: room.size.height, alignment: .topLeading)
                    .contentShape(Rectangle()) // the visible canvas clips input as well as drawing
                    .compositingGroup()
                    .opacity(detailsVisible ? Double(progress) : 0)
                    .animation(wanted ? curve : FilmLabExportPreviewMotion.phoneExit, value: detailsVisible)
                    .animation(wanted ? curve : FilmLabExportPreviewMotion.phoneExit, value: progress)
                    .clipped()
                    VStack(spacing: 3) {
                        Text(note(p, aspect: aspect)).font(Theme.Font.ui(13, .medium)).foregroundStyle(Theme.text)
                            .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.85)
                            .accessibilityIdentifier("filmlab.export.preview.note")
                        Text(L("A sketch of the layout. The app itself may differ a little."))
                            .font(Theme.Font.ui(11)).foregroundStyle(Theme.dim).lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .padding(.horizontal, 16)
                    .frame(height: Self.notesHeight)
                    .allowsHitTesting(false)
                    .offset(y: 12 + pose.whole.height)
                    .zIndex(-1)
                    .opacity(captionsVisible ? 1 : 0)
                    .animation(captionsVisible ? FilmLabExportPreviewMotion.crossfade : FilmLabExportPreviewMotion.phoneExit,
                               value: captionsVisible)
                }
                .frame(width: room.size.width, height: room.size.height, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            ZStack {
                if coachVisible {
                    FilmLabExportCoachMark(calm: calm)
                        .padding(.horizontal, 12).padding(.bottom, 5)
                        .transition(.opacity)
                }
            }
            // The canvas host clears inherited transactions; reinstate this fade at the leaf, like the phone.
            .animation(.easeOut(duration: FilmLabExportPreviewMotion.fade), value: coachVisible)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("filmlab.export.preview")
    }

    private func positionedPhone(content: FilmLabExportPreviewChoice, rect: CGRect,
                                 measuresGeometry: Bool = true) -> some View {
        let choices = previousChoice.map { [$0, content] } ?? [content]
        return FilmLabPhoneFrame(tappable: canToggleNear, onEmptyTap: { toggleNear() }) {
            ZStack {
                Color(white: content.dark ? 0.07 : 1)
                ZStack {
                    ForEach(choices, id: \.screenID) { item in
                        positionedFeed(item, measuresGeometry: measuresGeometry)
                            // First composite each opaque feed normally, then blend its complementary weight.
                            // Applying opacity to the paper and each child separately can expose empty white paper.
                            .blendMode(.normal)
                            .compositingGroup()
                            .opacity(Double(item.screenID == content.screenID ? feedMix : 1 - feedMix))
                            .allowsHitTesting(item.screenID == content.screenID)
                            .blendMode(.plusLighter)
                            .animation(FilmLabExportPreviewMotion.crossfade, value: feedMix)
                    }
                }
                .compositingGroup()
                .task(id: feedRevision) {
                    guard previousChoice != nil, feedMix == 0 else { return }
                    // Both layers now exist, even when a fast Reduce Motion switch reuses an outgoing identity.
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    revealFeed(displayed)
                }
            }
            .animation(mounted ? nearCurve : nil, value: content.dark)
        }
        // The entire hardware and screen share ONE exit opacity; no separate island/bezel settling tail.
        .compositingGroup()
        // Layout and hit testing always use the same logical body. Only one uniform scale/offset changes pose;
        // a second, scaled layout frame can feed a different size back into Catalyst's native view hierarchy.
        .frame(width: FilmLabPhoneMetrics.width, height: FilmLabPhoneMetrics.height, alignment: .topLeading)
        .scaleEffect(rect.width / FilmLabPhoneMetrics.width, anchor: .topLeading)
        .offset(x: rect.minX, y: rect.minY - Self.barHeight)
        .accessibilityIdentifier("filmlab.export.preview.phone")
    }

    private func positionedFeed(_ content: FilmLabExportPreviewChoice, measuresGeometry: Bool) -> some View {
        let p = content.purpose
        let shot = shot(p, content: content)
        let shots = postIDs.map { self.shot(p, id: $0, content: content) }
        return FilmLabPurposeFeed(kind: p.kind, second: content.second, dark: content.dark, name: p.name,
                                  shot: shot, shots: shots, showsPhoto: mounted,
                                  movingPhotoID: travel ? flightFrame : nil,
                                  ownsCheckTask: measuresGeometry,
                                  interactive: settled && content.screenID == displayed.screenID
                                      && choice.screenID == displayed.screenID,
                                  returningToCanvas: !wanted, isNear: near, onEmptyTap: { toggleNear() },
                                  onPhotoClicked: { posePreference.manual = true },
                                  onPhotoOpened: {
                                      if settled, content.screenID == displayed.screenID {
                                          selectPose(close: false, openingPhoto: true)
                                      }
                                  }, viewerID: photoViewer(for: content.screenID),
                                  pageSelection: photoPages, screenID: content.screenID)
            .overlayPreferenceValue(FilmLabExportPreviewPhotoKey.self) { anchor in
                GeometryReader { feed in
                    let measured = anchor.map {
                        FilmLabExportPreviewSlot(choice: content.id, frameID: $0.frameID, rect: feed[$0.bounds],
                                                 radius: $0.radius, bottomRadius: $0.bottomRadius)
                    }
                    Color.clear.onChange(of: measured, initial: true) { _, value in
                        guard measuresGeometry, wanted || !mounted, content.screenID == displayed.screenID,
                              let value, value.choice == displayed.id else { return }
                        if slot != value { slot = value }
                        beginIfReady()
                    }
                }
                .allowsHitTesting(false)
            }
            .overlayPreferenceValue(FilmLabExportPreviewFocusKey.self) { anchor in
                GeometryReader { feed in
                    let measured = anchor.map { FilmLabExportPreviewFocus(choice: content.id, rect: feed[$0]) }
                    Color.clear.onChange(of: measured, initial: true) { _, value in
                        guard measuresGeometry, wanted || !mounted, content.screenID == displayed.screenID,
                              let value, value.choice == displayed.id, focus != value,
                              !near || focus?.choice != content.id || focusIDs != postIDs else { return }
                        // Scrolling moves the anchor, not the camera. A changed selection still gets a new aim.
                        focus = value
                        focusIDs = postIDs
                    }
                }
                .allowsHitTesting(false)
            }
    }

    /// The two caption lines stay outside the scaled phone.
    private static let notesHeight: CGFloat = 62
    private static let coachHeight: CGFloat = 46

    /// The sheet's shape, where either border gives this picture one: the nearest shape the place shows.
    private func sheet(_ p: FilmLabExportPurpose, aspect: CGFloat) -> CGFloat? {
        guard let fits = p.fits, p.cropped(Double(aspect)) != nil else { return nil }
        return min(max(aspect, CGFloat(fits.lowerBound)), CGFloat(fits.upperBound))
    }

    private func viewTitle(_ p: FilmLabExportPurpose, second: Bool) -> String {
        switch (p.kind, second) {
        case (.instagram, false): L("Feed", as: "a preview")
        case (.instagram, true): L("Profile", as: "a preview")
        case (.xiaohongshu, false): L("Discover", as: "a preview")
        case (.xiaohongshu, true): L("Note", as: "a preview")
        case (_, false): postIDs.count > 1 ? L("Post", as: "export preview") : L("One Photo")
        case (_, true): L("Nine Photos")
        }
    }

    /// What the place does to this picture, in a line.
    private func note(_ p: FilmLabExportPurpose, aspect: CGFloat) -> String {
        if displayed.second || (postIDs.count > 1 && (p.kind == .moments || p.kind == .weibo)) {
            switch p.kind {
            case .instagram: return L("The profile shows a 3:4 tile. A tap opens the post.")
            case .moments, .weibo: return L("In a set, each thumbnail is a square. A tap shows it whole.")
            default: break
            }
        }
        // The preview's Instagram carousel uses 4:5, while the export recipe still allows its existing 3:4 sheet.
        // Describe the actual uploaded sheet through this window without changing the card or the export contract.
        let fileAspect = displayed.border == .none ? aspect : (sheet(p, aspect: aspect) ?? aspect)
        let cropped = p.kind == .instagram && fileAspect < 0.8 / 1.01
            ? FilmLabExportPurpose.Cropped.ends : p.cropped(Double(fileAspect))
        if let cropped { return FilmLabExportPurposeUI.cropLine((1, cropped), of: 1, place: p.name) }
        if displayed.border != .none, p.cropped(Double(aspect)) != nil {
            return displayed.border == .black ? L("With the black border, all of it shows.") : L("With the white border, all of it shows.")
        }
        if p.fits == nil, aspect > FilmLabPurposeFeed.single.upperBound * 1.01 || aspect < FilmLabPurposeFeed.single.lowerBound / 1.01 {
            return L("Very long pictures show their middle here. A tap shows it whole.")
        }
        return L("All of it shows. Nothing is cropped.")
    }
}

/// One live selection per feed identity. A task's captured View and both Reduce Motion poses use this same
/// reference; replacing a phone presentation cannot leave its counter/image on a different local @State page.
@MainActor
@Observable
final class FilmLabExportPreviewPageSelection {
    var byScreen: [String: LibraryFrame.ID] = [:]
    // The browser can finish loading after a check starts. Keep its current on-screen list beside the live page.
    var visibleIDs: [String: [LibraryFrame.ID]] = [:]
}

// Once the person has clicked the device, the zoom is theirs for the rest of this app session: no preview
// approaches on its own again (the owner, 2026-12-03: 手动控制放大).
@MainActor
@Observable
private final class FilmLabExportPreviewPosePreference {
    static let shared = FilmLabExportPreviewPosePreference()
    var manual = false
}

/// Only --filmlab-export-preview owns this one-shot request. A column entrance can tear down its presets after
/// arrival and clear the shared UI Bool. Keep the request alive across view remounts until that entrance is over.
/// With an existing frame in ordinary mode: --develop --filmlab-mode export --filmlab-export-purpose instagram
/// --filmlab-export-preview. In a check copy add --filmlab-export-device-click 3 to repeat the device click.
@MainActor
@Observable
private final class FilmLabExportPreviewLaunchCheck {
    static let shared = FilmLabExportPreviewLaunchCheck()
    private(set) var pending = CommandLine.arguments.contains("--filmlab-export-preview")
    private var graceTask: Task<Void, Never>?
    enum Action: String, CaseIterable { case whole, close, platform, photo }
    let steps: [(action: Action, seconds: Double)] = Action.allCases.compactMap { action in
        guard let n = FilmLabCheckArgs.value("--filmlab-export-\(action.rawValue)-at").flatMap(Double.init),
              n.isFinite, n >= 0 else { return nil }
        return (action: action, seconds: n)
    }.sorted { $0.seconds < $1.seconds }
    let tracing = CommandLine.arguments.contains("--filmlab-export-phase-log")
    @ObservationIgnored var firstArrival: TimeInterval?
    @ObservationIgnored var performed: Set<Action> = []

    func restoreIfNeeded() {
        guard pending, FilmLabFinish.shared.page == .export else { return }
        if !FilmLabExportPurposeUI.shared.previewing { FilmLabExportPurposeUI.shared.previewing = true }
    }

    func arrived() {
        guard pending, graceTask == nil else { return }
        restoreIfNeeded()
        // This task belongs to the launch, not a particular overlay/column identity; a remount never extends it.
        graceTask = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(FilmLabExportPreviewMotion.launchGraceDuration)) } catch { return }
            guard !Task.isCancelled else { return }
            restoreIfNeeded()
            pending = false
            graceTask = nil
        }
    }

    func finish() {
        pending = false
        graceTask?.cancel()
        graceTask = nil
    }
}

// MARK: - the picture

/// The page's own picture — the develop, Edit's pass over it (its 成片 watermarks), through Edit's crop — filling
/// whatever window a mock-up gives it, and cut by that window. On its chosen sheet first where a border gave it one.
struct FilmLabPurposeShot {
    let session: OpenFrameSession?
    let frame: LibraryFrame
    private let frameBorder: ExportRecipe.FrameBorder
    /// The shape of the picture with its all-around border, before platform bars.
    let aspect: CGFloat
    /// The available sheet's shape. Keep it even without a border, so all three Reduce Motion states stay drawn.
    let sheet: CGFloat?
    var border: FilmLabExportBorder = .white
    var pixels: FilmLabExportPreviewPixels? = nil
    var previewPoints: CGFloat = FilmLabPhoneMetrics.screenWidth
    var reducesMotion = false
    /// 导出's FilmLab mark over the picture, for each sheet choice (its pixels in the file differ): nil while it is off.
    var credit: [FilmLabExportBorder: FilmLabCreditMarkInput] = [:]

    /// The picture's own shape, and the border's bottom edge widened for 导出's FilmLab mark (of its short edge).
    let pictureAspect: CGFloat
    let footer: Double

    @MainActor init(session: OpenFrameSession?, frame: LibraryFrame, aspect: CGFloat, sheet: CGFloat?, border: FilmLabExportBorder = .white,
                    footer: Double = 0) {
        self.session = session
        self.frame = frame
        self.border = border
        self.pictureAspect = aspect
        self.footer = footer
        frameBorder = FilmLabFrameBorderSettings.shared.current
        let framed = CGFloat(frameBorder.aspect(around: Double(aspect), footer: footer))
        self.aspect = framed
        // Equal borders move the ratio toward square. A former platform crop can now fit.
        self.sheet = sheet.flatMap { bound in
            let cropped = aspect > bound ? framed > bound * 1.01 : framed < bound / 1.01
            return cropped ? bound : nil
        }
    }

    /// Only memory already held by the viewer/post. A cold cache uses the ordinary cross-fade instead.
    @MainActor func cachedPixels(model: AppServices) -> FilmLabExportPreviewPixels? {
        if let pixels { return pixels }
        let edit = session?.shownEdit ?? frame.edit
        guard let made = session?.developed ?? frame.shownDevelop else { return nil }
        let image: UIImage?
        if let session, edit.finishedActs(isComposite: frame.isComposite), session.layer2.picture != nil, let shown = session.layer2.shown {
            image = UIImage(cgImage: shown)
        } else {
            let ref = session?.developed == nil ? (Layer2Copies.shared.served(frame) ?? made.picture) : made.picture
            image = ThumbnailStore.shared.cachedAny(ref)
        }
        guard let image else { return nil }
        let base = DevelopedFrameView.finishedSize(frame: frame, edit: edit, model: model, developed: session?.developed)
        return FilmLabExportPreviewPixels(image: image,
                                         crop: frame.isPair || edit.printCrop.isIdentity ? nil : edit.printCrop.onFinished(base),
                                         baseSize: base)
    }

    /// What is uploaded: the sheet, or the picture.
    var fileAspect: CGFloat { border == .none ? aspect : (sheet ?? aspect) }
    var sheetColour: Color { border.colour }
    var hasFrameBorder: Bool { frameBorder.enabled }
    var frameColour: Color { frameBorder.colour == .black ? .black : .white }

    func innerPicture(in framed: CGSize) -> CGSize {
        let edges = frameBorder.previewEdges(in: framed, pictureAspect: Double(pictureAspect), footer: footer)
        return CGSize(width: framed.width - 2 * edges.inset, height: framed.height - 2 * edges.inset - edges.footer)
    }

    /// The widened bottom edge in a sheet of `framed` points.
    func footerPoints(in framed: CGSize) -> CGFloat {
        frameBorder.previewEdges(in: framed, pictureAspect: Double(pictureAspect), footer: footer).footer
    }

    func renditionSizes(_ width: CGFloat, _ height: CGFloat, border: FilmLabExportBorder)
        -> (file: CGSize, framed: CGSize, picture: CGSize) {
        let fa = border == .none ? aspect : (sheet ?? aspect)
        let file = width / max(height, 1) > fa ? CGSize(width: width, height: width / fa) : CGSize(width: height * fa, height: height)
        let framed = file.width / max(file.height, 1) > aspect ? CGSize(width: file.height * aspect, height: file.height)
                                                                : CGSize(width: file.width, height: file.width / aspect)
        return (file, framed, innerPicture(in: framed))
    }

    /// The file filling a `width` × `height` window, what does not fit cut away.
    @MainActor
    @ViewBuilder func filling(_ width: CGFloat, _ height: CGFloat) -> some View {
        if reducesMotion {
            ZStack {
                borderFade(width, height)
                    .id(frameBorder)
                    .transition(.opacity)
            }
            .animation(FilmLabExportPreviewMotion.crossfade, value: frameBorder)
        } else {
            rendition(width, height, border: border)
                .animation(FilmLabExportPreviewMotion.near, value: border)
                .animation(FilmLabExportPreviewMotion.near, value: frameBorder)
        }
    }

    @MainActor private func borderFade(_ width: CGFloat, _ height: CGFloat) -> some View {
        ZStack {
            // Stable images under all three opaque sheet states: no task is restarted for a border fade.
            ForEach(FilmLabExportBorder.allCases, id: \.self) { option in
                rendition(width, height, border: option)
                    // Blend the photo over its paper normally before adding the complete fade states.
                    // Inheriting plusLighter inside a rendition adds its white paper to the photo: all white.
                    .blendMode(.normal)
                    .compositingGroup()
                    .transaction { $0.animation = nil }
                    .opacity(option == border ? 1 : 0)
                    .blendMode(.plusLighter)
            }
        }
        // Complementary weights add to an opaque photo, rather than exposing the feed at mid-fade.
        .compositingGroup()
        .animation(FilmLabExportPreviewMotion.crossfade, value: border)
    }

    @MainActor
    private func rendition(_ width: CGFloat, _ height: CGFloat, border: FilmLabExportBorder) -> some View {
        let (file, framed, picture) = renditionSizes(width, height, border: border)
        return ZStack {
            (border == .none ? Color(white: 0.08) : border.colour)
                .frame(width: file.width, height: file.height)
            frameColour
                .frame(width: framed.width, height: framed.height)
                .opacity(frameBorder.enabled ? 1 : 0)
            Group {
                if let pixels { pixels }
                else if let session { FilmLabPurposeLook(session: session, frame: frame, pointSize: max(previewPoints, max(width, height))) }
                else { DevelopedFrameView(frame: frame, pointSize: max(previewPoints, max(width, height))) }
            }
            .frame(width: picture.width, height: picture.height)
            .overlay { if let mark = credit[border] { FilmLabCreditMarkOverlay(input: mark) } }
            .scaleEffect(frameBorder.enabled ? 1 : 1 + 2 / max(min(picture.width, picture.height), 1))
            .offset(y: -footerPoints(in: framed) / 2)
        }
        .frame(width: width, height: height)
        .clipped()
        .accessibilityHidden(true)
    }
}

/// The develop page's picture as its canvas draws it at rest (`DevelopCanvas.developedPicture`, `cut`).
private struct FilmLabPurposeLook: View {
    let session: OpenFrameSession
    let frame: LibraryFrame
    let pointSize: CGFloat

    @Environment(AppServices.self) private var model

    var body: some View {
        let edit = session.shownEdit
        if frame.isPair || edit.printCrop.isIdentity {
            whole(edit, pointSize)
        } else {
            let base = DevelopedFrameView.finishedSize(frame: frame, edit: edit, model: model, developed: session.developed)
            GeometryPicture(geometry: edit.printCrop.onFinished(base), imageSize: base) { points in
                whole(edit, max(points, pointSize))
            }
        }
    }

    @ViewBuilder private func whole(_ edit: FrameEdit, _ points: CGFloat) -> some View {
        let base = DevelopedFrameView(frame: frame, edit: edit, pointSize: points, developed: session.developed, cropsPrint: false)
        if edit.finishedActs(isComposite: frame.isComposite), session.layer2.picture != nil {
            Layer2Picture(live: session.layer2, pointSize: points) { base }
        } else {
            base
        }
    }
}

// MARK: - the phone

/// Logical points: an exact 19.5:9 screen, with an even bezel that is 2.5% of the outer width.
/// Keep these independent of the viewer: only the stage above scales the phone and its entire contents.
enum FilmLabPhoneMetrics {
    static let screenWidth: CGFloat = 402
    static let screenHeight: CGFloat = screenWidth * 19.5 / 9
    static let width: CGFloat = screenWidth / (1 - 2 * 0.025)
    static let bezel: CGFloat = width * 0.025
    static let height: CGFloat = screenHeight + 2 * bezel
    static let radius: CGFloat = width * 0.135
    static let screenRadius: CGFloat = radius - bezel
    static let statusHeight: CGFloat = 59
    static let island = CGRect(x: (screenWidth - 125) / 2, y: 11, width: 125, height: 37)
    static let titleHeight: CGFloat = 44
}

private struct FilmLabPhoneStatusBar: View {
    var body: some View {
        let width = FilmLabPhoneMetrics.screenWidth
        let island = FilmLabPhoneMetrics.island
        ZStack {
            TimelineView(.everyMinute) { tick in
                Text(verbatim: tick.date.formatted(.dateTime.locale(.autoupdatingCurrent)
                    .hour(.defaultDigits(amPM: .omitted)).minute(.twoDigits)))
                    .font(.system(size: width * 0.043, weight: .semibold))
                    .monospacedDigit()
            }
            .fixedSize()
            .position(x: island.minX / 2, y: island.midY)
            HStack(spacing: 5) {
                Image(systemName: "cellularbars")
                Image(systemName: "wifi")
                Image(systemName: "battery.100").font(.system(size: 17, weight: .medium))
            }
            .font(.system(size: 13, weight: .medium))
            .fixedSize()
            .position(x: (island.maxX + width) / 2, y: island.midY)
        }
        .frame(width: width, height: FilmLabPhoneMetrics.statusHeight)
        .accessibilityHidden(true)
    }
}

/// The hardware outline only; content is a separate, logical-size screen, ready to host another feed later.
struct FilmLabPhoneFrame<Content: View>: View {
    let content: Content
    let tappable: Bool
    let onEmptyTap: () -> Void
    @State private var pointing = false

    init(tappable: Bool, onEmptyTap: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.content = content()
        self.tappable = tappable
        self.onEmptyTap = onEmptyTap
    }

    var body: some View {
        let screen = RoundedRectangle(cornerRadius: FilmLabPhoneMetrics.screenRadius, style: .continuous)
        let shell = RoundedRectangle(cornerRadius: FilmLabPhoneMetrics.radius, style: .continuous)
        ZStack {
            // The fill and its inset stroke share explicit bounds BEFORE the stack sees the screen's size.
            // Neither a content proposal nor the outer scale can leave page background between these layers.
            shell.fill(.black)
                .frame(width: FilmLabPhoneMetrics.width, height: FilmLabPhoneMetrics.height)
                .overlay {
                    shell.strokeBorder(Color(white: 0.25), lineWidth: 1)
                        .frame(width: FilmLabPhoneMetrics.width, height: FilmLabPhoneMetrics.height)
                        .allowsHitTesting(false)
                }
            content
                .frame(width: FilmLabPhoneMetrics.screenWidth, height: FilmLabPhoneMetrics.screenHeight, alignment: .top)
                .overlay(alignment: .top) {
                    let island = FilmLabPhoneMetrics.island
                    Capsule().fill(.black).frame(width: island.width, height: island.height).padding(.top, island.minY)
                        .allowsHitTesting(false) // decorative: the same screen hit surface owns clicks below it
                        .accessibilityHidden(true)
                }
                .clipShape(screen)
                // Paint black OVER the glass edge. A background cannot cover its antialiased white fringe.
                // A centred stroke crosses the clip boundary, covering its antialiasing rather than repeating it.
                .overlay { screen.stroke(.black, lineWidth: 3).allowsHitTesting(false) }
        }
        .frame(width: FilmLabPhoneMetrics.width, height: FilmLabPhoneMetrics.height)
        .overlay {
            // The bezel owns its ring above the glass, with a hole for the native scroll view and photo gestures.
            Color.clear
                .contentShape(FilmLabPhoneBezel(), eoFill: true)
                .onTapGesture(perform: onEmptyTap)
                .allowsHitTesting(tappable)
                .accessibilityHidden(true)
        }
        .clipShape(shell)
        .contentShape(shell)
        #if targetEnvironment(macCatalyst)
        .onContinuousHover { phase in
            switch phase {
            case .active where tappable:
                pointing = true
                MacCursor.previewPointingHand()
            default:
                clearPointer()
            }
        }
        .onChange(of: tappable) { _, enabled in
            if !enabled { clearPointer() }
        }
        .onDisappear { clearPointer() }
        #endif
    }

    private func clearPointer() {
        guard pointing else { return }
        pointing = false
        MacCursor.arrow()
    }
}

private struct FilmLabPhoneBezel: Shape {
    func path(in rect: CGRect) -> Path {
        let inset = FilmLabPhoneMetrics.bezel
        var path = RoundedRectangle(cornerRadius: FilmLabPhoneMetrics.radius, style: .continuous).path(in: rect)
        path.addPath(RoundedRectangle(cornerRadius: FilmLabPhoneMetrics.screenRadius, style: .continuous)
            .path(in: rect.insetBy(dx: inset, dy: inset)))
        return path
    }
}

private extension MacCursor {
    // Catalyst uses the same AppKit cursor lookup as the divider and colour wheel.
    static func previewPointingHand() {
        guard let cls = NSClassFromString("NSCursor") else { return }
        let selector = NSSelectorFromString("pointingHandCursor")
        guard (cls as AnyObject).responds(to: selector),
              let cursor = (cls as AnyObject).perform(selector)?.takeUnretainedValue() else { return }
        _ = cursor.perform(NSSelectorFromString("set"))
    }
}

/// One place's feed, laid out at 402 logical points wide before the whole phone is scaled once.
struct FilmLabPurposeFeed: View {
    let kind: FilmLabExportPurpose.Kind
    let second: Bool
    let dark: Bool
    let name: String
    let shot: FilmLabPurposeShot
    let shots: [FilmLabPurposeShot]
    var showsPhoto = true
    var movingPhotoID: LibraryFrame.ID? = nil
    var ownsCheckTask = true
    var interactive = true
    var returningToCanvas = false
    var isNear = true
    var onEmptyTap: () -> Void = {}
    /// A real click on a thumbnail was taken: from here the zoom is the person's.
    var onPhotoClicked: () -> Void = {}
    var onPhotoOpened: () -> Void = {}
    @Binding var viewerID: LibraryFrame.ID?
    let pageSelection: FilmLabExportPreviewPageSelection
    let screenID: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset: CGFloat = 0
    @State private var horizontalDragging = false
    @State private var feedContentHeight: CGFloat = 0
    @State private var feedScrollMarker = 0
    @State private var feedScrollRevision = 0
    @State private var scrollHandle = FilmLabPreviewFeedScroll()
    @State private var verticalDragging = false
    @State private var feedDragStart: CGFloat = 0
    @State private var carouselRects: [CGRect] = []
    @State private var thumbnailRects: [LibraryFrame.ID: CGRect] = [:]
    @State private var lastDragAt = Date.distantPast
    @State private var viewerExpanded = false
    @State private var viewerRevision = 0
    @State private var openedPost = false
    @State private var ranChecks = false

    private var pageID: LibraryFrame.ID? {
        get { pageSelection.byScreen[screenID] }
        nonmutating set { pageSelection.byScreen[screenID] = newValue }
    }
    private var ids: [LibraryFrame.ID] { shots.map { $0.frame.id } }
    private var page: Int { pageID.flatMap { ids.firstIndex(of: $0) } ?? 0 }
    // Render from this body value's shots; actions (including sleeping checks) use the latest published list.
    private var currentIDs: [LibraryFrame.ID] { pageSelection.visibleIDs[screenID] ?? ids }
    private var currentPage: Int { pageID.flatMap { currentIDs.firstIndex(of: $0) } ?? 0 }
    private var calm: Bool { reduceMotion || FilmLabExportPreviewMotion.calmCheck }
    private var selectionAnimation: Animation {
        calm ? FilmLabExportPreviewMotion.crossfade : FilmLabExportPreviewMotion.photo
    }
    private var width: CGFloat { FilmLabPhoneMetrics.screenWidth }
    private var height: CGFloat { FilmLabPhoneMetrics.screenHeight }
    private var isNotePage: Bool { kind == .xiaohongshu && (second || openedPost) }
    /// A page with nothing under it: a 小红书 note, an Instagram profile (its grid is the end of the page).
    private var endsHere: Bool { isNotePage || (kind == .instagram && second && !openedPost) }
    private static let noteBottomHeight: CGFloat = 50
    private var feedHeight: CGFloat {
        height - FilmLabPhoneMetrics.statusHeight - FilmLabPhoneMetrics.titleHeight
            - (isNotePage ? Self.noteBottomHeight : 0)
    }
    // Wall-time input debounce, not a motion duration: a completed drag must never become a click.
    private static let dragTapGuard: TimeInterval = 0.18
    private var tapAllowed: Bool { Date().timeIntervalSince(lastDragAt) > Self.dragTapGuard }
    private var canTapFeed: Bool { interactive && viewerID == nil && !horizontalDragging && !verticalDragging && tapAllowed }
    private static let feedSpace = "filmlab.preview.feed"
    // iOS 17's proxy targets view IDs. These non-layout markers approximate the check's requested offset.
    private static let feedMarkerStep: CGFloat = 32
    private struct FeedScrollMarker: Hashable { let index: Int }
    private var feedMarkerCount: Int { max(1, Int((feedContentHeight / Self.feedMarkerStep).rounded(.up))) }

    /// The shapes one picture alone is shown at in a feed that has no stated range (朋友圈, 微博): a judgement, from
    /// how they look.
    static let single: ClosedRange<CGFloat> = 0.5...2.0

    private var paper: Color { dark ? Color(white: 0.07) : .white }
    private var ink: Color { dark ? Color(white: 0.92) : Color(white: 0.1) }
    private var bar: Color { dark ? Color(white: 0.24) : Color(white: 0.86) }
    private var faint: Color { dark ? Color(white: 0.16) : Color(white: 0.93) }
    private var hairline: Color { dark ? Color(white: 0.18) : Color(white: 0.9) }
    private var feedPaper: Color { kind == .xiaohongshu && !second && !openedPost ? faint : paper }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                if showsPhoto {
                    FilmLabPhoneStatusBar().foregroundStyle(ink).background(paper)
                } else {
                    Color.clear.frame(width: width, height: FilmLabPhoneMetrics.statusHeight)
                }
                Group {
                    if isNotePage {
                        noteHeader
                    } else {
                        Text(name).font(.system(size: 17, weight: .semibold)).foregroundStyle(ink)
                    }
                }
                .frame(maxWidth: .infinity).frame(height: FilmLabPhoneMetrics.titleHeight)
                .background(paper)
                .overlay(alignment: .bottom) { hairline.frame(height: 1) }
            }
            .contentShape(Rectangle())
            .onTapGesture { if canTapFeed { onEmptyTap() } }
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        feedPosts.fixedSize(horizontal: false, vertical: true)
                        if !endsHere {
                            placeholderPosts.fixedSize(horizontal: false, vertical: true)
                        }
                    }
                        .frame(width: width, alignment: .top)
                        .frame(minHeight: endsHere ? feedHeight : height * 1.8, alignment: .top)
                        .padding(.bottom, endsHere ? 0 : 60)
                        .background(feedPaper)
                        // Keep the fallback tap inside the native scroll view. Photo taps have child priority.
                        .contentShape(Rectangle())
                        .onTapGesture { if canTapFeed { onEmptyTap() } }
                        .background(alignment: .topLeading) {
                            FilmLabPreviewFeedScrollProbe(handle: scrollHandle).frame(width: 0, height: 0)
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { feedContentHeight = $0 }
                        .overlay(alignment: .topLeading) {
                            VStack(spacing: 0) {
                                ForEach(0..<feedMarkerCount, id: \.self) { index in
                                    Color.clear.frame(height: Self.feedMarkerStep)
                                        .id(FeedScrollMarker(index: index))
                                }
                            }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                }
                .frame(width: width, height: feedHeight)
                .background(feedPaper)
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.always)
                .scrollDisabled(!interactive || horizontalDragging || viewerID != nil)
                .animation(selectionAnimation, value: openedPost)
                #if targetEnvironment(macCatalyst)
                .simultaneousGesture(feedDragGesture)
                #endif
                .onChange(of: feedScrollRevision) { _, _ in
                    withAnimation(returningToCanvas ? FilmLabExportPreviewMotion.crossfade : selectionAnimation) {
                        proxy.scrollTo(FeedScrollMarker(index: feedScrollMarker), anchor: .top)
                    }
                }
            }
            .frame(width: width, height: feedHeight)
            if isNotePage {
                noteBottomBar
            }
        }
        .frame(width: width, height: height, alignment: .top)
        .background(feedPaper)
        .overlayPreferenceValue(FilmLabExportPreviewThumbnailsKey.self) { anchors in
            GeometryReader { screen in
                let resolved = anchors.mapValues { screen[$0] }
                Color.clear.onChange(of: resolved, initial: true) { _, rects in
                    if thumbnailRects != rects { thumbnailRects = rects }
                }
            }
            .allowsHitTesting(false)
        }
        .overlay(alignment: .topLeading) {
            // Anchor preferences measure thumbnails only. The live viewer reads pageID in the ordinary view
            // tree: unchanged grid anchors must not keep an old preference closure's page/image on screen.
            if let viewerID,
               let rect = thumbnailRects[pageID ?? viewerID] ?? thumbnailRects[viewerID] ?? thumbnailRects[shot.frame.id] {
                wholePhoto(from: rect)
            }
        }
        .overlayPreferenceValue(FilmLabExportPreviewCarouselKey.self) { anchors in
            GeometryReader { screen in
                let rects = anchors.map { screen[$0] }
                Color.clear.onChange(of: rects, initial: true) { _, value in carouselRects = value }
            }
            .allowsHitTesting(false)
        }
        .coordinateSpace(name: Self.feedSpace)
        .animation(calm ? nil : FilmLabExportPreviewMotion.near, value: shot.border)
        .onChange(of: viewerID) { _, id in
            // openPhoto already set the shared page. A pose becoming visible must not reset it to the opening ID.
            if id == nil { viewerExpanded = false }
        }
        .onChange(of: pageID) { old, new in
            guard ownsCheckTask else { return }
            let from = old.flatMap { ids.firstIndex(of: $0) } ?? 0
            let to = new.flatMap { ids.firstIndex(of: $0) } ?? 0
            if from != to { logStep(from: from, to: to, accepted: true, reason: "display-state") }
        }
        .onChange(of: interactive) { _, enabled in
            if !enabled { verticalDragging = false }
        }
        .onChange(of: ids, initial: true) { _, now in
            // Publish the actual ForEach/grid input, not the array captured by an earlier .task value.
            // Only the geometry owner publishes/runs checks; the two Reduce Motion poses share this list.
            if ownsCheckTask { pageSelection.visibleIDs[screenID] = now }
            if let pageID, !now.contains(pageID) { self.pageID = nil }
            if let viewerID, !now.contains(viewerID) { closePhoto(animated: false) }
            dragOffset = 0; horizontalDragging = false
        }
        .onChange(of: showsPhoto) { _, visible in
            if !visible { pageID = nil; closePhoto(animated: false); ranChecks = false }
        }
        .task(id: interactive) {
            // Reduce Motion keeps two feeds mounted; their shared page gets exactly one scripted step.
            guard ownsCheckTask, interactive, !ranChecks else { return }
            ranChecks = true
            await runChecks()
        }
    }

    private func scrollFeed(to points: CGFloat) {
        let offset = min(max(points, 0), max(feedContentHeight - 1, 0))
        feedScrollMarker = min(Int((offset / Self.feedMarkerStep).rounded()), feedMarkerCount - 1)
        // A second request for the same marker must still work after the user has scrolled by hand.
        feedScrollRevision &+= 1
    }

    /// Mouse drags do not drive Catalyst's native scroll pan. Keep wheel/touch scrolling native; only a mostly
    /// vertical click-drag outside a carousel writes the existing scroll view's offset directly.
    private var feedDragGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .named(Self.feedSpace))
            .onChanged { drag in
                guard interactive, viewerID == nil, !horizontalDragging else { return }
                if !verticalDragging {
                    guard abs(drag.translation.height) > abs(drag.translation.width),
                          !carouselRects.contains(where: { $0.contains(drag.startLocation) }),
                          let start = scrollHandle.beginDrag() else { return }
                    feedDragStart = start
                    verticalDragging = true
                }
                lastDragAt = .now
                scrollHandle.drag(to: feedDragStart - drag.translation.height)
            }
            .onEnded { drag in
                guard verticalDragging else { return }
                lastDragAt = .now
                verticalDragging = false
                scrollHandle.settle(at: feedDragStart - drag.predictedEndTranslation.height, calm: calm)
            }
    }

    @ViewBuilder private var feedPosts: some View {
        switch (kind, second) {
        case (.instagram, false): instagramFeed
        case (.instagram, true): if openedPost { instagramFeed } else { instagramProfile }
        case (.xiaohongshu, false): if openedPost { noteOpen } else { discover }
        case (.xiaohongshu, true): noteOpen
        case (.weibo, _): weibo
        default: moments
        }
    }

    private var placeholderPosts: some View {
        VStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { _ in
                hairline.frame(height: 1).padding(.top, 14)
                if kind == .moments {
                    let column = width - 14 - 36 - 10 - 14
                    post(column: column) {
                        Rectangle().fill(faint).frame(width: column * 0.9, height: width * 0.65)
                    }
                } else if kind == .xiaohongshu && !second && !openedPost {
                    let side = (width - 18) / 2
                    HStack(alignment: .top, spacing: 6) {
                        cell(side) { Rectangle().fill(faint).frame(width: side, height: side * 1.2) }
                        cell(side) { Rectangle().fill(bar).frame(width: side, height: side) }
                    }
                    .padding(6)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 9) {
                            face(kind == .weibo ? 36 : 26)
                            VStack(alignment: .leading, spacing: 6) { words(72); words(48, 6) }
                            Spacer()
                            symbol("ellipsis", 14)
                        }
                        Rectangle().fill(faint).frame(height: width * 0.5)
                        words(width * 0.64)
                        HStack(spacing: 14) { words(54, 6); words(38, 6); Spacer(); symbol("heart", 14) }
                    }
                    .padding(14)
                }
            }
        }
        .frame(width: width)
        .background(feedPaper)
        .accessibilityHidden(true)
    }

    /// Anchor the actual post window before the phone is scaled. Only this photo is hidden for the matched move;
    /// the surrounding feed/hardware can fade independently. No picture view is created while merely measuring.
    private func photo(_ width: CGFloat, _ height: CGFloat, radius: CGFloat = 0, bottomRadius: CGFloat = 0,
                       source: FilmLabPurposeShot? = nil) -> some View {
        let source = source ?? shot
        return Color(white: 0.08).frame(width: width, height: height)
            .overlay { if showsPhoto, movingPhotoID != source.frame.id { source.filling(width, height) } }
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: radius, bottomLeadingRadius: bottomRadius,
                                             bottomTrailingRadius: bottomRadius, topTrailingRadius: radius,
                                             style: .continuous))
            .contentShape(Rectangle())
            .onTapGesture { openPhoto(source.frame.id, clicked: true) }
            .anchorPreference(key: FilmLabExportPreviewPhotoKey.self, value: .bounds) {
                source.frame.id == shot.frame.id
                    ? FilmLabExportPreviewPhotoAnchor(bounds: $0, frameID: source.frame.id,
                                                      radius: radius, bottomRadius: bottomRadius) : nil
            }
            .anchorPreference(key: FilmLabExportPreviewThumbnailsKey.self, value: .bounds) { [source.frame.id: $0] }
    }

    /// One flat identity domain, even when 3 columns become 2: nested row ForEach would destroy moving cells.
    private func postGrid(_ layout: FilmLabExportPostLayout, cornerRadius: CGFloat = 0) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(Array(shots.prefix(layout.rects.count)), id: \.frame.id) { source in
                let index = ids.firstIndex(of: source.frame.id) ?? 0
                let rect = layout.rects[index]
                photo(rect.width, rect.height, radius: cornerRadius, bottomRadius: cornerRadius, source: source)
                    .overlay {
                        if index == 8, layout.overflow > 0 {
                            Color.black.opacity(0.45).allowsHitTesting(false)
                            Text("+\(layout.overflow)").font(.system(size: 26, weight: .semibold)).foregroundStyle(.white)
                                .allowsHitTesting(false)
                        }
                    }
                    .offset(x: rect.minX, y: rect.minY)
                    .transition(calm ? .opacity : .opacity.combined(with: .scale(scale: 0.86)))
            }
        }
        .frame(width: layout.size.width, height: layout.size.height, alignment: .topLeading)
        .animation(selectionAnimation, value: ids)
    }

    /// Three retained pages follow the hand; committing a page and releasing its translation is one spring.
    private func carousel(_ w: CGFloat, aspect: CGFloat, radius: CGFloat = 0) -> some View {
        let h = w / aspect
        return VStack(spacing: 0) {
            pageStrip(w, h, full: false)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(alignment: .topTrailing) { pageCounter.padding(9) }
                .contentShape(Rectangle())
                .simultaneousGesture(pageGesture(width: w))
                .onTapGesture { if canTapFeed { onEmptyTap() } }
                .accessibilityLabel(L("Post", as: "export preview"))
                .accessibilityValue("\(page + 1)/\(shots.count)")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: turnPage(1)
                    case .decrement: turnPage(-1)
                    @unknown default: break
                    }
                }
                .anchorPreference(key: FilmLabExportPreviewPhotoKey.self, value: .bounds) {
                    FilmLabExportPreviewPhotoAnchor(bounds: $0, frameID: shots.indices.contains(page) ? shots[page].frame.id : shot.frame.id,
                                                   radius: radius, bottomRadius: radius)
                }
                .anchorPreference(key: FilmLabExportPreviewCarouselKey.self, value: .bounds) { [$0] }
            if shots.count > 1 { pageDots(w: w).frame(height: 22) }
        }
    }

    private func pageStrip(_ w: CGFloat, _ h: CGFloat, full: Bool) -> some View {
        ZStack(alignment: .topLeading) {
            (full ? Color.black : Color(white: 0.08))
            ForEach(Array(shots.enumerated()).filter { abs($0.offset - page) <= 1 }, id: \.element.frame.id) { item in
                if showsPhoto, movingPhotoID != item.element.frame.id {
                    let aspect = item.element.fileAspect
                    let fitWidth = min(width, (height - 110) * aspect)
                    let fitHeight = fitWidth / max(aspect, 0.0001)
                    item.element.filling(full && (calm || viewerExpanded) ? fitWidth : w,
                                         full && (calm || viewerExpanded) ? fitHeight : h)
                        .frame(width: w, height: h)
                        .offset(x: calm ? 0 : CGFloat(item.offset - page) * w + dragOffset)
                        .opacity(calm && item.offset != page ? 0 : 1)
                }
            }
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .clipped()
        .animation(horizontalDragging ? nil : selectionAnimation, value: dragOffset)
        .animation(returningToCanvas ? FilmLabExportPreviewMotion.crossfade : selectionAnimation, value: pageID)
        .animation(selectionAnimation, value: viewerExpanded)
    }

    private var livePage: Int {
        min(max(0, Int((CGFloat(page) - dragOffset / max(viewerID == nil ? carouselWidth : width, 1)).rounded())),
            max(0, shots.count - 1))
    }

    private var carouselWidth: CGFloat { kind == .xiaohongshu && !second && !openedPost ? (width - 18) / 2 : width }

    private var pageCounter: some View {
        Group {
            if shots.count > 1 {
                Text("\(livePage + 1) / \(shots.count)").font(.system(size: 11, weight: .medium)).monospacedDigit()
                    .foregroundStyle(.white).padding(.horizontal, 8).padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: Capsule())
            }
        }
        .allowsHitTesting(false)
    }

    private func pageDots(w: CGFloat) -> some View {
        HStack(spacing: 5) {
            let start = min(max(0, livePage - 4), max(0, shots.count - 10))
            ForEach(start..<min(start + 10, shots.count), id: \.self) { i in
                Circle().fill(i == livePage ? ink : bar).frame(width: 5, height: 5)
            }
        }
        .frame(width: w)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func pageGesture(width w: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { drag in
                lastDragAt = .now
                updateDrag(drag.translation, width: w)
            }
            .onEnded { drag in
                lastDragAt = .now
                finishDrag(drag.translation, predicted: drag.predictedEndTranslation, width: w)
            }
    }

    private func updateDrag(_ translation: CGSize, width w: CGFloat) {
        guard interactive, currentIDs.count > 1,
              horizontalDragging || abs(translation.width) > abs(translation.height) else { return }
        horizontalDragging = true
        lastDragAt = .now
        let outward = (currentPage == 0 && translation.width > 0)
            || (currentPage == currentIDs.count - 1 && translation.width < 0)
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) { dragOffset = min(max(translation.width, -w), w) * (outward ? 0.24 : 1) }
    }

    private func finishDrag(_ translation: CGSize, predicted: CGSize, width w: CGFloat) {
        guard horizontalDragging else { return }
        lastDragAt = .now
        // Nearest page for a slow release; the predicted endpoint lets a short fast flick cross halfway.
        let projected = predicted.width
        let step = abs(projected) >= w * 0.5 ? (projected < 0 ? 1 : -1) : 0
        horizontalDragging = false
        withAnimation(selectionAnimation) {
            turnPage(step, source: "drag")
            dragOffset = 0
        }
    }

    private func turnPage(_ step: Int, source: String = "action") {
        let liveIDs = currentIDs
        let from = pageID.flatMap { liveIDs.firstIndex(of: $0) } ?? 0
        // A sleeping check holds a feed value from before opening. The open-view binding is the live authority;
        // do not reject its step merely because that value's feed-photo visibility is older than the viewer.
        guard showsPhoto || viewerID != nil else {
            logStep(from: from, to: from, accepted: false, reason: "photo-hidden-\(source)"); return
        }
        guard liveIDs.count > 1 else {
            logStep(from: from, to: from, accepted: false, reason: "single-photo-\(source)"); return
        }
        let next = min(max(0, from + step), liveIDs.count - 1)
        withAnimation(selectionAnimation) { pageID = liveIDs[next] }
        let to = pageID.flatMap { liveIDs.firstIndex(of: $0) } ?? 0
        let accepted = to == next && next != from
        logStep(from: from, to: to, accepted: accepted,
                reason: "\(next == from ? "boundary" : accepted ? "shared-page" : "write-not-observed")-\(source)")
    }

    private func logStep(from: Int, to: Int, accepted: Bool, reason: String) {
        guard CommandLine.arguments.contains("--filmlab-export-open-photo")
            || CommandLine.arguments.contains("--filmlab-export-carousel-demo") else { return }
        // One-based pages, matching the counter. FileHandle avoids Swift 6's shared mutable C stderr global.
        let line = "[preview6] step from=\(from + 1) to=\(to + 1) accepted=\(accepted) reason=\(reason) count=\(currentIDs.count) captured=\(ids.count) screen=\(screenID) selection=\(ObjectIdentifier(pageSelection)) owner=\(ownsCheckTask)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }

    /// `clicked` is the person's own click; a check's scripted opening says nothing about who holds the zoom.
    private func openPhoto(_ id: LibraryFrame.ID, clicked: Bool = false) {
        let liveIDs = currentIDs
        guard canTapFeed, let index = liveIDs.firstIndex(of: id) else { return }
        if clicked {
            // On the whole phone a thumbnail is too small to mean itself: the click brings the screen up close.
            guard isNear else { onEmptyTap(); return }
            onPhotoClicked()
        }
        _ = scrollHandle.beginDrag() // catch any native bounce at its visible offset before opening the thumbnail
        pageID = liveIDs[index]
        if kind == .instagram || kind == .xiaohongshu {
            openedPost = true
            scrollFeed(to: 0)
            return
        }
        viewerRevision += 1
        viewerID = id
        viewerExpanded = false
        onPhotoOpened()
        // Mount at the thumbnail first; its next task turn starts the same grow used by a real click.
    }

    private func closePhoto(animated: Bool = true) {
        viewerRevision += 1
        let ticket = viewerRevision
        guard viewerID != nil else { return }
        if !animated { viewerExpanded = false; viewerID = nil; return }
        withAnimation(returningToCanvas ? FilmLabExportPreviewMotion.crossfade : selectionAnimation,
                      completionCriteria: .removed) {
            viewerExpanded = false
        } completion: {
            guard viewerRevision == ticket, !viewerExpanded else { return }
            viewerID = nil
        }
    }

    private func wholePhoto(from thumbnail: CGRect) -> some View {
        let expanded = calm || viewerExpanded
        let rect = expanded ? CGRect(x: 0, y: 55, width: width, height: height - 110) : thumbnail
        return ZStack(alignment: .topLeading) {
            Color.black.opacity(viewerExpanded ? 1 : 0)
            pageStrip(rect.width, rect.height, full: true)
                .overlay {
                    let source = shots.indices.contains(page) ? shots[page] : shot
                    let fitWidth = min(width, (height - 110) * source.fileAspect)
                    Color.clear
                        .frame(width: expanded ? fitWidth : rect.width,
                               height: expanded ? fitWidth / max(source.fileAspect, 0.0001) : rect.height)
                        .anchorPreference(key: FilmLabExportPreviewPhotoKey.self, value: .bounds) {
                            FilmLabExportPreviewPhotoAnchor(bounds: $0, frameID: source.frame.id, radius: 0, bottomRadius: 0)
                        }
                        .allowsHitTesting(false)
                }
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .opacity(calm ? (viewerExpanded ? 1 : 0) : 1)
            pageCounter.frame(width: width).offset(y: height - 44).opacity(viewerExpanded ? 1 : 0)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .contentShape(Rectangle())
        // One fixed-size screen owns all three click regions, including letterbox, status area and counter.
        // Named coordinates are unscaled phone points in both poses, never the moving picture's local bounds.
        .onTapGesture(count: 1, coordinateSpace: .named(Self.feedSpace)) { point in photoTap(point) }
        .simultaneousGesture(pageGesture(width: width))
        .animation(returningToCanvas ? FilmLabExportPreviewMotion.crossfade : selectionAnimation, value: viewerExpanded)
        .task(id: viewerID) {
            guard viewerID != nil, interactive else { return }
            await Task.yield()
            guard !Task.isCancelled, interactive, !returningToCanvas else { return }
            withAnimation(selectionAnimation) { viewerExpanded = true }
        }
    }

    private func photoTap(_ point: CGPoint) {
        guard interactive, !horizontalDragging, tapAllowed else { return }
        if point.x < width / 3 { turnPage(-1, source: "screen-tap") }
        else if point.x > width * 2 / 3 { turnPage(1, source: "screen-tap") }
        else { closePhoto() }
    }

    private func runChecks() async {
        guard CommandLine.arguments.contains("--filmlab-export-carousel-demo")
            || FilmLabCheckArgs.value("--filmlab-export-open-photo") != nil
            || FilmLabCheckArgs.value("--filmlab-export-feed-scroll") != nil else { return }
        do {
            // Arrival is complete before this task starts; leave the default near approach time to settle.
            try await Task.sleep(for: .seconds(FilmLabExportPreviewMotion.zoomInResponse * 1.5))
            guard interactive, !Task.isCancelled else { return }
            if let points = FilmLabCheckArgs.value("--filmlab-export-feed-scroll").flatMap(Double.init), points.isFinite {
                scrollFeed(to: CGFloat(max(0, points)))
            }
            if CommandLine.arguments.contains("--filmlab-export-carousel-demo"), currentIDs.count > 1,
               kind == .instagram || kind == .xiaohongshu {
                if kind == .instagram && second { openPhoto(currentIDs[0]) }
                pageID = currentIDs[0]
                let w = carouselWidth
                // Update exactly the real drag's state in small steps, then use its predicted-release path.
                for step in 1...24 {
                    try await Task.sleep(for: .seconds(0.025 * FilmLabExportPreviewMotion.slow))
                    guard interactive, !Task.isCancelled else { return }
                    updateDrag(CGSize(width: -w * 0.5 * CGFloat(step) / 24, height: 0), width: w)
                }
                finishDrag(CGSize(width: -w * 0.5, height: 0), predicted: CGSize(width: -w * 0.7, height: 0), width: w)
            }
            if let n = FilmLabCheckArgs.value("--filmlab-export-open-photo").flatMap(Int.init),
               n > 0, n <= currentIDs.count, kind == .moments || kind == .weibo {
                openPhoto(currentIDs[n - 1])
                try await Task.sleep(for: .seconds(2 * FilmLabExportPreviewMotion.slow))
                guard interactive, !Task.isCancelled else {
                    logStep(from: currentPage, to: currentPage, accepted: false,
                            reason: Task.isCancelled ? "cancelled-open-photo-check" : "inactive-open-photo-check")
                    return
                }
                turnPage(currentPage + 1 < currentIDs.count ? 1 : -1, source: "open-photo-check")
                try await Task.sleep(for: .seconds(2 * FilmLabExportPreviewMotion.slow))
                guard interactive, !Task.isCancelled else { return }
                closePhoto()
            }
        } catch {
            logStep(from: currentPage, to: currentPage, accepted: false, reason: "cancelled-check")
            horizontalDragging = false
            dragOffset = 0
        }
    }

    // MARK: the parts

    private func words(_ w: CGFloat, _ h: CGFloat = 8) -> some View {
        Capsule().fill(bar).frame(width: w, height: h)
    }

    private func face(_ d: CGFloat, square: Bool = false) -> some View {
        RoundedRectangle(cornerRadius: square ? d * 0.16 : d / 2, style: .continuous).fill(bar).frame(width: d, height: d)
    }

    private func symbol(_ name: String, _ size: CGFloat = 17) -> some View {
        Image(systemName: name).font(.system(size: size, weight: .regular)).foregroundStyle(ink)
    }

    /// The profile/second view keeps its placeholders; the chosen photographs occupy its first nine cells.
    private func grid(_ w: CGFloat, tile: CGFloat, gap: CGFloat, rows: Int) -> some View {
        let layout = FilmLabExportPostLayout.grid(count: min(shots.count, 9), side: (w - gap * 2) / 3,
                                                  columns: 3, gap: gap, tile: tile,
                                                  overflow: kind == .weibo ? max(0, shots.count - 9) : 0)
        let side = (w - gap * 2) / 3
        return ZStack(alignment: .topLeading) {
            ForEach(0..<(rows * 3), id: \.self) { i in
                Rectangle().fill((i / 3 + i % 3) % 2 == 0 ? bar : faint)
                    .frame(width: side, height: side / tile)
                    .offset(x: CGFloat(i % 3) * (side + gap), y: CGFloat(i / 3) * (side / tile + gap))
            }
            postGrid(layout)
        }
        .frame(width: w, height: CGFloat(rows) * (side / tile + gap) - gap, alignment: .topLeading)
        .anchorPreference(key: FilmLabExportPreviewFocusKey.self, value: .bounds) { $0 }
    }

    // MARK: Instagram

    private var instagramFeed: some View {
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    face(26)
                    words(72)
                    Spacer()
                    symbol("ellipsis", 14)
                }
                .padding(.horizontal, 10).frame(height: 44)
                carousel(width, aspect: FilmLabExportPostLayouts.instagram(aspect: shot.fileAspect))
                HStack(spacing: 14) {
                    symbol("heart")
                    symbol("bubble.right")
                    symbol("paperplane")
                    Spacer()
                    symbol("bookmark")
                }
                .padding(.horizontal, 12).frame(height: 40)
                VStack(alignment: .leading, spacing: 7) {
                    words(64)
                    words(width * 0.7)
                    words(width * 0.45)
                }
                .padding(.horizontal, 12)
            }
            .anchorPreference(key: FilmLabExportPreviewFocusKey.self, value: .bounds) { $0 }
            // Subsequent posts use the same complete author/photo/caption/footer sketch as every platform.
            // The old, unfinished second post was a full-width 402 pt grey block ahead of those extra posts.
        }
    }

    private var instagramProfile: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                face(54)
                ForEach(0..<3, id: \.self) { _ in
                    VStack(spacing: 6) { words(22, 10); words(34, 6) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.top, 14)
            VStack(alignment: .leading, spacing: 7) {
                words(86)
                words(width * 0.55)
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 14)
            // The profile's tiles are 3:4.
            grid(width, tile: 0.75, gap: 2, rows: 3)
        }
    }

    // MARK: 朋友圈

    private var moments: some View {
        let column = width - 14 - 36 - 10 - 14
        return VStack(alignment: .leading, spacing: 0) {
            post(column: column) {
                if second {
                    grid(column * 0.92, tile: 1, gap: 4, rows: 3)
                } else {
                    postGrid(FilmLabExportPostLayouts.moments(count: shots.count, aspect: shot.fileAspect))
                }
            }
            .anchorPreference(key: FilmLabExportPreviewFocusKey.self, value: .bounds) { $0 }
            hairline.frame(height: 1)
            post(column: column) { Rectangle().fill(faint).frame(width: column * 0.68, height: column * 0.45) }
            hairline.frame(height: 1)
            post(column: column) { EmptyView() }
        }
    }

    /// A moment: a square face, a name, a line of words, what was posted, when.
    private func post<Posted: View>(column: CGFloat, @ViewBuilder _ posted: () -> Posted) -> some View {
        HStack(alignment: .top, spacing: 10) {
            face(36, square: true)
            VStack(alignment: .leading, spacing: 9) {
                words(70, 9)
                words(column * 0.8)
                posted()
                HStack {
                    words(40, 6)
                    Spacer()
                    RoundedRectangle(cornerRadius: 3).fill(faint).frame(width: 26, height: 16)
                        .overlay { symbol("ellipsis", 10) }
                }
            }
            .frame(width: column, alignment: .leading)
        }
        .padding(.horizontal, 14).padding(.vertical, 14)
    }

    // MARK: 微博

    private var weibo: some View {
        let column = width - 28
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 9) {
                        face(36)
                        VStack(alignment: .leading, spacing: 6) { words(78, 9); words(52, 6) }
                        Spacer()
                        symbol("chevron.down", 11)
                    }
                    words(column * 0.9)
                    words(column * 0.6)
                    if second {
                        grid(column, tile: 1, gap: 4, rows: 3)
                    } else {
                        postGrid(FilmLabExportPostLayouts.weibo(count: shots.count, aspect: shot.fileAspect, width: column),
                                 cornerRadius: shots.count == 1 ? 6 : 0)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
                .padding(.horizontal, 14).padding(.top, 14)
                HStack {
                    ForEach(["arrowshape.turn.up.right", "bubble.left", "hand.thumbsup"], id: \.self) { s in
                        HStack(spacing: 5) { symbol(s, 14); words(18, 6) }.frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 42)
            }
            .anchorPreference(key: FilmLabExportPreviewFocusKey.self, value: .bounds) { $0 }
            faint.frame(height: 8)
            HStack(spacing: 9) {
                face(36)
                VStack(alignment: .leading, spacing: 6) { words(64, 9); words(44, 6) }
                Spacer()
            }
            .padding(.horizontal, 14).padding(.top, 14)
            VStack(alignment: .leading, spacing: 8) { words(column * 0.85); words(column * 0.5) }
                .padding(.horizontal, 14).padding(.top, 10)
        }
    }

    // MARK: 小红书

    private var discover: some View {
        let gap: CGFloat = 6
        let w = (width - gap * 3) / 2
        return HStack(alignment: .top, spacing: gap) {
            VStack(spacing: gap) {
                cell(w) {
                    // The schematic cover shares the open note's hand-driven carousel.
                    let aspect = FilmLabExportPostLayouts.xiaohongshu(aspect: shot.fileAspect)
                    carousel(w, aspect: aspect, radius: 6)
                }
                .anchorPreference(key: FilmLabExportPreviewFocusKey.self, value: .bounds) { $0 }
                cell(w) { Rectangle().fill(bar).frame(width: w, height: w * 1.1) }
                cell(w) { Rectangle().fill(bar).frame(width: w, height: w) }
            }
            VStack(spacing: gap) {
                cell(w) { Rectangle().fill(bar).frame(width: w, height: w) }
                cell(w) { Rectangle().fill(bar).frame(width: w, height: w * 4 / 3) }
                cell(w) { Rectangle().fill(bar).frame(width: w, height: w * 1.2) }
            }
        }
        .padding(gap)
    }

    /// A note in the two-column feed: its cover, its title, who and how many hearts.
    private func cell<Cover: View>(_ w: CGFloat, @ViewBuilder _ cover: () -> Cover) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            cover()
            VStack(alignment: .leading, spacing: 7) {
                words(w * 0.8)
                words(w * 0.5)
                HStack(spacing: 5) {
                    face(14)
                    words(min(38, w * 0.3), 6)
                    Spacer(minLength: 2)
                    symbol("heart", 11)
                }
            }
            .padding(8)
        }
        .frame(width: w)
        .background(paper)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var noteHeader: some View {
        HStack(spacing: 8) {
            symbol("chevron.left", 14)
            face(28)
            words(64)
            Spacer()
            Capsule().fill(Color(red: 0.98, green: 0.23, blue: 0.29)).frame(width: 52, height: 24)
            symbol("arrowshape.turn.up.right", 16)
        }
        .padding(.horizontal, 14)
    }

    private var noteOpen: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                carousel(width, aspect: FilmLabExportPostLayouts.xiaohongshu(aspect: shot.fileAspect))
                VStack(alignment: .leading, spacing: 9) {
                    Capsule().fill(ink.opacity(dark ? 0.4 : 0.24)).frame(width: width * 0.6, height: 11)
                    words(width * 0.82)
                    words(width * 0.74)
                    words(width * 0.4)
                    HStack(spacing: 8) {
                        ForEach([52, 64, 46], id: \.self) { tagWidth in
                            Capsule().fill(Color(red: 0.24, green: 0.42, blue: 0.70).opacity(0.35))
                                .frame(width: CGFloat(tagWidth), height: 7)
                        }
                    }
                    words(62, 6)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
            }
            .anchorPreference(key: FilmLabExportPreviewFocusKey.self, value: .bounds) { $0 }
            hairline.frame(height: 1)
            VStack(alignment: .leading, spacing: 13) {
                words(76)
                HStack(spacing: 9) {
                    face(22)
                    Capsule().fill(faint).frame(height: 26)
                }
                ForEach(0..<3, id: \.self) { index in
                    HStack(alignment: .top, spacing: 8) {
                        face(26)
                        VStack(alignment: .leading, spacing: 6) {
                            words(54, 6)
                            words(width * (index == 1 ? 0.37 : 0.54))
                            if index == 0 { words(width * 0.32) }
                        }
                        Spacer()
                        symbol("heart", 13)
                    }
                }
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 16)
        }
    }

    private var noteBottomBar: some View {
        HStack(spacing: 14) {
            Capsule().fill(faint).frame(height: 28)
                .overlay(alignment: .leading) {
                    HStack(spacing: 6) {
                        symbol("pencil", 12)
                        words(52, 6)
                    }
                    .padding(.leading, 10)
                }
            ForEach(["heart", "star", "bubble.right"], id: \.self) { action in
                HStack(spacing: 4) {
                    symbol(action, 16)
                    words(14, 5)
                }
            }
        }
        .padding(.horizontal, 14).frame(width: width, height: Self.noteBottomHeight)
        .background(paper)
        .overlay(alignment: .top) { hairline.frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { if canTapFeed { onEmptyTap() } }
    }
}

/// A weak handle to the existing native scroll view, not a second scroller. SwiftUI's wheel/touch path stays
/// intact; Catalyst's click-drag uses the same content offset and the same content/viewport bounds.
@MainActor
private final class FilmLabPreviewFeedScroll {
    weak var view: UIScrollView?

    func beginDrag() -> CGFloat? {
        guard let view else { return nil }
        let current = view.layer.presentation()?.bounds.minY ?? view.contentOffset.y
        view.layer.removeAllAnimations()
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: current), animated: false)
        // Undo rubber compression when catching an end-bounce, so the first mouse delta does not compress it twice.
        let limits = bounds(of: view)
        let edge = min(max(current, limits.lowerBound), limits.upperBound)
        let excess = current - edge
        return edge + excess / (0.55 * max(0.001, 1 - abs(excess) / max(view.bounds.height, 1)))
    }

    func drag(to proposed: CGFloat) {
        guard let view else { return }
        let limits = bounds(of: view)
        let y = Self.rubberOffset(proposed, lower: limits.lowerBound, upper: limits.upperBound,
                                  viewport: view.bounds.height)
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: y), animated: false)
    }

    func settle(at proposed: CGFloat, calm: Bool) {
        guard let view else { return }
        let limits = bounds(of: view)
        let y = min(max(proposed, limits.lowerBound), limits.upperBound)
        let change = { view.contentOffset = CGPoint(x: view.contentOffset.x, y: y) }
        if calm { change() }
        else {
            UIView.animate(withDuration: FilmLabExportPreviewMotion.feedSettleDuration, delay: 0,
                           usingSpringWithDamping: 0.9, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction], animations: change)
        }
    }

    private func bounds(of view: UIScrollView) -> ClosedRange<CGFloat> {
        let lower = -view.adjustedContentInset.top
        return lower...max(lower, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
    }

    static func rubberOffset(_ proposed: CGFloat, lower: CGFloat, upper: CGFloat, viewport: CGFloat) -> CGFloat {
        let edge = min(max(proposed, lower), upper)
        let excess = proposed - edge
        return edge + excess * 0.55 / (1 + abs(excess) * 0.55 / max(viewport, 1))
    }
}

private struct FilmLabPreviewFeedScrollProbe: UIViewRepresentable {
    let handle: FilmLabPreviewFeedScroll
    func makeUIView(context: Context) -> Probe { Probe(handle: handle) }
    func updateUIView(_ view: Probe, context: Context) { view.resolve() }

    final class Probe: UIView {
        let handle: FilmLabPreviewFeedScroll
        init(handle: FilmLabPreviewFeedScroll) {
            self.handle = handle
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func didMoveToSuperview() { super.didMoveToSuperview(); resolve() }
        override func didMoveToWindow() { super.didMoveToWindow(); resolve() }
        override func layoutSubviews() { super.layoutSubviews(); resolve() }
        func resolve() {
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView { handle.view = scroll; return }
                ancestor = view.superview
            }
        }
    }
}

private struct FilmLabExportPreviewCarouselKey: PreferenceKey {
    static var defaultValue: [Anchor<CGRect>] { [] }
    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

private struct FilmLabExportPreviewThumbnailsKey: PreferenceKey {
    static var defaultValue: [LibraryFrame.ID: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [LibraryFrame.ID: Anchor<CGRect>],
                       nextValue: () -> [LibraryFrame.ID: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

// MARK: - pure post geometry (phone points; no image work)

struct FilmLabExportPostLayout {
    let rects: [CGRect]
    let overflow: Int
    var size: CGSize {
        CGSize(width: rects.map(\.maxX).max() ?? 0, height: rects.map(\.maxY).max() ?? 0)
    }

    static func grid(count: Int, side: CGFloat, columns: Int, gap: CGFloat = 4, tile: CGFloat = 1,
                     overflow: Int = 0) -> Self {
        Self(rects: (0..<max(0, count)).map { i in
            CGRect(x: CGFloat(i % columns) * (side + gap), y: CGFloat(i / columns) * (side / tile + gap),
                   width: side, height: side / tile)
        }, overflow: overflow)
    }
}

enum FilmLabExportPostLayouts {
    static func moments(count: Int, aspect: CGFloat) -> FilmLabExportPostLayout {
        let n = min(max(1, count), 9)
        if n == 1 {
            let a = min(max(aspect, 0.5), 2)
            let box: CGFloat = (402 - 14 - 36 - 10 - 14) * 0.68
            return FilmLabExportPostLayout(rects: [CGRect(x: 0, y: 0, width: a >= 1 ? box : box * a,
                                                          height: a >= 1 ? box / a : box)], overflow: 0)
        }
        // Four stays two 86 pt cells wide; it never expands to fill the post's column.
        return .grid(count: n, side: 86, columns: n == 4 ? 2 : min(n, 3))
    }

    static func weibo(count: Int, aspect: CGFloat, width: CGFloat) -> FilmLabExportPostLayout {
        let n = min(max(1, count), 9)
        if n == 1 {
            let a = min(max(aspect, 0.75), 16.0 / 9.0)
            let w = a >= 1 ? width : width * 0.62
            return FilmLabExportPostLayout(rects: [CGRect(x: 0, y: 0, width: w, height: w / a)], overflow: 0)
        }
        return .grid(count: n, side: (width - 8) / 3, columns: n == 4 ? 2 : min(n, 3),
                     overflow: max(0, count - 9))
    }

    static func instagram(aspect: CGFloat) -> CGFloat { min(max(aspect, 4.0 / 5.0), 1.91) }
    static func xiaohongshu(aspect: CGFloat) -> CGFloat { min(max(aspect, 3.0 / 4.0), 4.0 / 3.0) }
}

// MARK: - coach preference (tests inject a private defaults suite)

struct FilmLabExportCoachPreference {
    static let key = "filmlab.export.previewCoachSeen"
    let defaults: UserDefaults
    let forced: Bool
    var shouldShow: Bool { forced || !defaults.bool(forKey: Self.key) }
    func dismiss() { if !forced { defaults.set(true, forKey: Self.key) } }
}

// MARK: - first preview's hint

private struct FilmLabExportCoachMark: View {
    let calm: Bool
    @State private var bob = false

    var body: some View {
        VStack(spacing: 4) {
            Text(L("Hold ⌘ and pick a few to see them together"))
                .font(.system(size: 13, weight: .medium)).foregroundStyle(Color(white: 0.94))
                .lineLimit(1).minimumScaleFactor(0.8)
                .padding(.horizontal, 13).padding(.vertical, 7)
                .background(Color.black.opacity(0.76), in: Capsule())
                .overlay { Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5) }
            FilmLabExportCoachArrow().stroke(Theme.accent, style: StrokeStyle(lineWidth: 2.25, lineCap: .round, lineJoin: .round))
                .frame(width: 18, height: 15)
                .offset(y: calm ? 0 : (bob ? 3 : 0))
                .animation(calm ? nil : .easeInOut(duration: FilmLabExportPreviewMotion.coachBobDuration)
                    .repeatForever(autoreverses: true), value: bob)
                .accessibilityHidden(true)
        }
        .task(id: calm) {
            bob = false
            guard !calm else { return }
            bob = true
        }
        .accessibilityIdentifier("filmlab.export.preview.coach")
        .allowsHitTesting(false)
    }
}

private struct FilmLabExportCoachArrow: Shape {
    func path(in rect: CGRect) -> Path {
        Path { p in
            p.move(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            p.move(to: CGPoint(x: rect.minX, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}
