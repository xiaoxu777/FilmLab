//  FilmLabMotionFlight.swift — one photograph travelling between the kept library and the new develop page.
//
//  Geometry is in the page host's unscaled window points. The plate is one UIImageView; Core Animation moves its
//  bounds, position and sampling transform. No display tick writes observable state, asks for a decode, or keeps a
//  develop page alive. Cached pictures retain their crop recipe: stretching a cropped/edged thumbnail to `shown`
//  would match the outside rectangle and still move the photograph at the hand-off (trap 33).

import SwiftUI
import UIKit

private struct FilmLabFlightKey: EnvironmentKey { static let defaultValue: FilmLabMotionFlight? = nil }
private struct FilmLabFlightSourceKey: EnvironmentKey { static let defaultValue: FilmLabFlightSourceContext? = nil }
private struct FilmLabFlightPreviewKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var filmLabFlight: FilmLabMotionFlight? {
        get { self[FilmLabFlightKey.self] } set { self[FilmLabFlightKey.self] = newValue }
    }
    fileprivate var flightSource: FilmLabFlightSourceContext? {
        get { self[FilmLabFlightSourceKey.self] } set { self[FilmLabFlightSourceKey.self] = newValue }
    }
    fileprivate var flightPreview: Bool {
        get { self[FilmLabFlightPreviewKey.self] } set { self[FilmLabFlightPreviewKey.self] = newValue }
    }
}

enum FilmLabFlightSourceRole: Hashable { case cell, preview }
private struct FilmLabFlightSourceContext {
    let row: MacImage
    let role: FilmLabFlightSourceRole
}

/// The selected tile owns its displayed bitmap even after ThumbnailStore evicts it. A camera
/// tile already includes its camera crop. FrameView's pixels still need the held frame's map.
struct FilmLabFlightPixels: PreferenceKey {
    struct Drawn {
        let image: UIImage
        let picture: PictureRef?
        var frame: LibraryFrame?
    }
    static var defaultValue: Drawn? { nil }
    static func reduce(value: inout Drawn?, nextValue: () -> Drawn?) {
        if let next = nextValue() { value = next }
    }
}

/// Viewport (normalised) → this already-decoded bitmap (normalised). A second map removes a baked edge continuously
/// during the flight, without re-rendering the photo or changing its measured material/profile.
struct FilmLabFlightAsset {
    var image: UIImage
    var pictureRef: PictureRef?
    var map = MaskMatrix.identity
    var landingMap: MaskMatrix?
    var imageToSource: MaskMatrix?
    var carriesEdge = false
    var gate: MaskMatrix? // Photographed gate → this bitmap, including scan registration.
    var displaySize: CGSize?
    var identity: ObjectIdentifier { image.cgImage.map(ObjectIdentifier.init) ?? ObjectIdentifier(image) }

    @MainActor static func cached(frame: LibraryFrame, edit: FrameEdit, developed: DevelopedPicture? = nil,
                                  original: Bool = false, model: AppServices, drawn: FilmLabFlightPixels.Drawn? = nil) -> FilmLabFlightAsset? {
        let made = original ? nil : (developed ?? frame.shownDevelop)
        let ref = original ? (frame.originalPicture ?? frame.picture) : (made?.picture ?? frame.picture)
        let served = !original && developed == nil && made != nil ? (Layer2Copies.shared.served(frame) ?? ref) : ref
        let displayed = drawn?.picture == served ? drawn?.image : nil
        guard let image = displayed ?? ThumbnailStore.shared.cachedAny(served) else { return nil }
        let source = CGSize(width: frame.originalSize.width, height: frame.originalSize.height)
        let base = made.map { CGSize(width: $0.size.width, height: $0.size.height) } ?? source
        var asset = FilmLabFlightAsset(image: image, pictureRef: served)
        // The library can still be displaying the open session's bare develop after leaving Develop.
        // Its saved edit includes the edge. Register this bitmap using the edit that produced the displayed pixels.
        var bitmapEdit = edit, printCrop = edit.printCrop
        if edit.filmEdge.effective, let made, let session = model.openSession(frame.id), !session.showsFilmEdge,
           session.developed?.picture == made.picture, !session.isCatchingUp {
            bitmapEdit = session.canvasEdit
            printCrop = bitmapEdit.printCrop
        } else if developed == nil, made != nil, edit.printCrop == frame.edit.printCrop {
            printCrop = FollowedCrops.shared.onDevelop(frame)       // as the tile it takes off from draws it
        }
        asset.imageToSource = made == nil ? .identity : model.finishedToSource(frame, edit: bitmapEdit)
        asset.carriesEdge = made != nil && bitmapEdit.filmEdge.effective
        if made != nil {
            if !frame.isPair, !printCrop.isIdentity {
                asset.map = MaskFrame.view(finished: .identity, printCrop: printCrop, finishedSize: base)
                asset.displaySize = printCrop.onFinished(base).outputSize(for: base)
            }
        } else {
            let geometry = edit.pictureGeometry(source: frame.originalSize)
            // The bitmap is the whole source, while FrameView draws through its geometry.
            asset.map = MaskFrame.finished(picture: geometry, source: source)
            if !geometry.isIdentity { asset.displaySize = geometry.outputSize(for: source) }
        }
        guard asset.map.m.allSatisfy({ $0.isFinite }), asset.map.inverted.m.allSatisfy({ $0.isFinite }) else { return nil }
        return asset
    }

    /// The canvas recipe, also re-read at departure. FramePicture's asynchronous load can warm the cache without
    /// evaluating its parent/flight modifier again; a nil asset in the first geometry receipt is not permanent.
    @MainActor static func canvas(frame: LibraryFrame, edit: FrameEdit, developed: DevelopedPicture?,
                                 original: Bool, model: AppServices) -> FilmLabFlightAsset? {
        var asset = cached(frame: frame, edit: edit, developed: developed, original: original, model: model)
        if !original, edit.finishedActs(isComposite: frame.isComposite), let cg = model.openSession(frame.id)?.layer2.shown {
            asset?.image = UIImage(cgImage: cg)
            asset?.pictureRef = nil
        }
        return asset
    }

}

// FramePicture requests the kept develop (sometimes its Layer 2 copy) by a different cache key
// from the strip's camera thumbnail. Lend only the Develop canvas this frame's other sources.
struct FilmLabCanvasSource {
    let frame: LibraryFrame
    let edit: FrameEdit
    let served: PictureRef

    @MainActor init?(frame: LibraryFrame, edit: FrameEdit) {
        guard let kept = frame.shownDevelop else { return nil }
        self.frame = frame
        self.edit = edit
        self.served = Layer2Copies.shared.served(frame) ?? kept.picture
    }

    var cameraFrame: LibraryFrame {
        var camera = frame
        camera.developed = nil
        return camera
    }
}

private struct FilmLabCanvasSourceKey: EnvironmentKey { static let defaultValue: FilmLabCanvasSource? = nil }
extension EnvironmentValues {
    var filmLabCanvasSource: FilmLabCanvasSource? {
        get { self[FilmLabCanvasSourceKey.self] }
        set { self[FilmLabCanvasSourceKey.self] = newValue }
    }
}

@MainActor @Observable
final class FilmLabMotionFlight {
    enum Phase { case idle, flyingIn, landedWaitingForPicture, fading, flyingOut, holdingOut, holdingIn }
    nonisolated static let space = "filmlab.motion-flight.window"
    /// MacLibraryGo has no view environment. The front host lends it a weak reference, never a retained window.
    static weak var current: FilmLabMotionFlight?
    private(set) var phase = Phase.idle
    private(set) var generation = 0
    private(set) var rowID: MacImage.ID?
    private(set) var frameID: LibraryFrame.ID?
    private(set) var libraryOpacity: Double = 1
    private(set) var inward = true
    private var intendedMode: WorkspaceMode = .develop
    var atLibrary: Bool { lastRoute == nil }
    var probeCellRect: CGRect? { sources[.cell]?.rect }
    @ObservationIgnored private var navigateLink: CADisplayLink?
    @ObservationIgnored private var handoffReason: String?
    @ObservationIgnored private var lastBare: (id: LibraryFrame.ID, edit: FrameEdit, asset: FilmLabFlightAsset)?
    // Catalog adoption can finish after the user has already pressed Library.
    private static var libraryRequested = false
    private(set) var mounted = false
    private(set) var usesSnapshot = false
    var reduce = false
    @ObservationIgnored weak var surface: FilmLabFlightSurface?
    // The column lends only its stable outer bounds, in the same host space as the photo endpoints.
    @ObservationIgnored fileprivate var columnRect: CGRect?
    @ObservationIgnored private var sources: [FilmLabFlightSourceRole: Endpoint] = [:]
    @ObservationIgnored private var target: Target?
    @ObservationIgnored private var departure: Endpoint?
    @ObservationIgnored private var movingUntil: CFTimeInterval = 0
    @ObservationIgnored private var motion = 0
    @ObservationIgnored private var began: CFTimeInterval = 0
    @ObservationIgnored private var readyAt: CFTimeInterval?
    @ObservationIgnored private var lastRoute: Route?
    @ObservationIgnored private var reverseCanLand = false
    @ObservationIgnored private var returnDestination: Endpoint?
    @ObservationIgnored private var expectedInAspect: CGFloat?
    @ObservationIgnored private var inDestination: (rect: CGRect, clip: CGRect?)?
    @ObservationIgnored private var returnHoldFading = false

    struct Endpoint {
        var row: MacImage.ID
        var rect: CGRect
        var asset: FilmLabFlightAsset
        var epoch: Int
        var radius: CGFloat = 0
        var opacity: Float = 1
        var owner: UUID?
    }
    private struct Target {
        var id: LibraryFrame.ID
        var rect: CGRect
        var clip: CGRect?
        var asset: FilmLabFlightAsset?
        var ready: Bool
        var refreshAsset: @MainActor () -> FilmLabFlightAsset?
    }
    var active: Bool { phase != .idle }
    func hasSourceCell(_ id: MacImage.ID) -> Bool { sources[.cell]?.row == id && sources[.cell]?.epoch == generation }
    /// An endpoint can still own pixels evicted from ThumbnailStore. Borrow only an exact native
    /// reference, never a pre-cropped camera tile or a live Layer 2 composite as its uncut source.
    func retainedImage(for ref: PictureRef, row: MacImage.ID, frame: UUID) -> UIImage? {
        if target?.id == frame, let asset = target?.asset, asset.pictureRef == ref { return asset.image }
        return sources.values.first { $0.row == row && $0.asset.pictureRef == ref }?.asset.image
    }
    func hidesOrReveals(_ id: LibraryFrame.ID) -> Bool {
        (phase == .flyingIn || phase == .landedWaitingForPicture || phase == .fading) && (frameID == nil || frameID == id)
    }
    func rememberBare(_ asset: FilmLabFlightAsset, frame: LibraryFrame, edit: FrameEdit) {
        guard frame.edit.filmEdge.effective, !edit.filmEdge.effective, !asset.carriesEdge else { return }
        lastBare = (frame.id, edit, asset)
    }
    var calm: Bool { reduce || FilmLabFlightOptions.calm }
    var duration: Double {
        if phase == .holdingIn || phase == .holdingOut { return fadeDuration }
        return (calm ? 0.15 : inward ? 0.50 : 0.55) * FilmLabFlightOptions.slow
    }
    var fadeDuration: Double { (calm ? 0.15 : 0.12) * FilmLabFlightOptions.slow }
    var ownsTransition: Bool { active && !FilmLabFlightOptions.off }
    var hidesPicture: Bool { active && !calm && phase != .fading && phase != .holdingOut && phase != .holdingIn }

    func reportSource(_ row: MacImage, role: FilmLabFlightSourceRole, rect: CGRect, asset: FilmLabFlightAsset,
                      epoch: Int, inLibrary: Bool, owner: UUID) {
        guard inLibrary, epoch == generation else { return }
        guard rect.flightValid else {
            forgetSource(row.id, role: role, owner: owner)
            return
        }
        let browser = MacLibraryBrowser.shared
        guard browser.selection.contains(row.id) else { return }
        if let focus = browser.focus, browser.selection.contains(focus), focus != row.id { return }
        if let surface, surface.bounds.flightValid, !surface.bounds.insetBy(dx: -0.5, dy: -0.5).contains(rect) {
            forgetSource(row.id, role: role, owner: owner)
            return
        }
        var endpoint = Endpoint(row: row.id, rect: rect, asset: asset, epoch: epoch, owner: owner)
        if role == .cell {
            endpoint.radius = MacMetric.pt(4) * InterfaceScale.current(.macPoints)
            if FilmLabRollFilterState.shared.current != .rejected && FilmLabFlags.shared.flag(row) == .reject {
                endpoint.opacity = 0.3
            }
        }
        sources[role] = endpoint
        if !inward, role == .cell, row.id == rowID, epoch == generation,
           phase == .flyingOut || (phase == .fading && handoffReason == "returned") {
            let previous = returnDestination
            returnDestination = endpoint
            guard reverseCanLand || previous?.rect != rect || previous?.asset.map != asset.map
                    || previous?.asset.identity != asset.identity else { return }
            reverseCanLand = false
            handoffReason = nil; phase = .flyingOut
            // The return bitmap is the canvas's, which can differ from the cell's edged/cropped preview.
            let sampling: MaskMatrix
            if let source = departure?.asset.imageToSource, let destination = asset.imageToSource {
                let mapped = source.inverted.after(destination).after(asset.map)
                sampling = mapped.m.allSatisfy({ $0.isFinite }) && mapped.inverted.m.allSatisfy({ $0.isFinite })
                    ? mapped : (departure?.asset.map ?? .identity)
            } else { sampling = departure?.asset.map ?? .identity }
            surface?.blend(to: asset)
            travel(to: rect, map: sampling, reverse: true, clip: rect)
        }
    }

    func forgetSource(_ row: MacImage.ID, role: FilmLabFlightSourceRole, owner: UUID) {
        guard sources[role]?.row == row, sources[role]?.owner == owner else { return }
        sources[role] = nil
        if role == .cell, !inward, phase == .fading, handoffReason == "returned" {
            later(0.8) { flight in
                guard flight.phase == .fading, flight.handoffReason == "returned", flight.sources[.cell] == nil else { return }
                flight.handoffReason = "cell-unmounted"; flight.finishHandoff()
            }
        }
    }

    private static var openRequest = 0
    /// Submit the travelling plate on the press. Start catalog adoption after the next display callback.
    static func open(_ row: MacImage, mode: WorkspaceMode, model: AppServices, navigate: @escaping @MainActor () async -> Void) {
        libraryRequested = false
        let flight = current
        let prepared = flight?.prepare(row, mode: mode, model: model) == true
        let ticket = flight?.generation
        // The latest press owns the destination before the route exists. A slower earlier press must not write it back.
        openRequest += 1
        let request = openRequest
        FilmLabModeMotion.wanted = mode
        MacDevelopWanted.surface = mode == .edit ? .edit : .develop
        let finishing = mode == .personalize || mode == .export
        MacDevelopWanted.step = finishing ? .format : mode == .develop ? .filmAndPaper : nil
        if finishing { FilmLabFinish.shared.page = mode == .export ? .export : .personalize }
        func followRoute() {
            Task { @MainActor in
                guard !libraryRequested, request == openRequest, !prepared || flight?.generation == ticket else {
                    // Called back to 图库 before the route was made: nothing is wanted any more.
                    if libraryRequested, request == openRequest {
                        MacDevelopWanted.surface = nil; MacDevelopWanted.step = nil; FilmLabModeMotion.wanted = nil
                    }
                    return
                }
                FilmLabMotionFlightProbe.navigation()
                FilmLabColumnEntrance.arm(frame: row.develop?.frameID, inLibrary: MacShellPath.develop(model.router.path) == nil)
                MacLibraryBrowser.shared.fullGrid = false
                await navigate()
                if libraryRequested, MacShellPath.develop(model.router.path) != nil { model.router.toLibrary() }
                if request == openRequest, flight?.generation == ticket, MacShellPath.develop(model.router.path) == nil {
                    FilmLabColumnEntrance.pending = nil
                    MacDevelopWanted.surface = nil; MacDevelopWanted.step = nil; FilmLabModeMotion.wanted = nil
                    flight?.end()
                }
            }
        }
        if prepared, let flight, flight.phase == .flyingIn {
            flight.navigateLink = FilmLabModeProbe.frameClock { [weak flight] _ in
                flight?.navigateLink?.invalidate(); flight?.navigateLink = nil
                followRoute()
            }
        } else { followRoute() }
    }

    /// Capture and commit while Develop is still stable. Clearing the route before this flush forces the new
    /// library layout through it as well; the measured cell can retarget in that layout's normal CA commit.
    static func toLibrary(model: AppServices, navigate: (@MainActor () -> Void)? = nil) {
        libraryRequested = true
        guard MacShellPath.develop(model.router.path) != nil else {
            if let flight = current, flight.active && flight.inward {
                if flight.reverseToCell() { flight.revealLibrary() } else { flight.end() }
                FilmLabColumnEntrance.pending = nil
                MacDevelopWanted.surface = nil; MacDevelopWanted.step = nil; FilmLabModeMotion.wanted = nil
            }
            return
        }
        let leave = navigate ?? { model.router.toLibrary() }
        guard let flight = current, flight.beginOut(model: model) else { leave(); return }
        let ticket = flight.generation
        let path = model.router.path
        DispatchQueue.main.async { [weak flight] in
            guard let flight, flight.generation == ticket, model.router.path == path else { return }
            leave()
        }
    }

    private func prepare(_ row: MacImage, mode: WorkspaceMode, model: AppServices) -> Bool {
        let perf = FilmLabPerfTour.begin("prepare cell flight")
        defer { FilmLabPerfTour.end(perf) }
        guard MacShellPath.develop(model.router.path) == nil else { return false }
        intendedMode = mode
        target = nil
        if FilmLabFlightOptions.off {
            FilmLabMotionFlightProbe.baseline("in-off"); return false
        }
        if active { return holdPage(inward: true, row: row.id, reason: "interruption") }
        guard !calm, !mockup(mode), MacLibraryBrowser.shared.selection.contains(row.id),
              let surface, var source = sources[.cell], source.row == row.id, source.epoch == generation else {
            return holdPage(inward: true, row: row.id, reason: calm ? "reduce-motion" : mockup(mode) ? "export-preview" : "no-visible-cell")
        }
        let start = source.rect
        interrupt()
        began = CACurrentMediaTime(); readyAt = nil
        FilmLabMotionFlightProbe.begin("in", source: start, destination: nil)
        guard surface.capturePage(excluding: start) else {
            return holdPage(inward: true, row: row.id, reason: "no-page-snapshot")
        }
        let decorated = mode == .personalize || mode == .export
        if !decorated, source.asset.carriesEdge, let id = row.develop?.frameID, let frame = model.library.frame(id),
           let geometry = model.filmEdge(for: frame, edit: model.openSession(id)?.edit ?? frame.edit)?.geometry {
            let (box, tilt, centre) = geometry.pictureBox
            let gate = MaskFrame.gate(.init(canvasMM: geometry.canvasMM, box: box, tilt: tilt, centre: centre)).inverted
            if gate.m.allSatisfy({ $0.isFinite }) { source.asset.gate = gate }
        }
        let predicted = predictDestination(row, source: source, decorated: decorated, model: model, room: surface.bounds.size)
        expectedInAspect = predicted.picture.width / predicted.picture.height
        rowID = row.id; frameID = row.develop?.frameID
        departure = source
        departure?.asset.landingMap = predicted.map
        inward = true; mounted = false; usesSnapshot = true
        libraryOpacity = 1; phase = .flyingIn
        CATransaction.begin()
        surface.show(source.asset, at: start, radius: source.radius, opacity: source.opacity, preserveBackdrop: true)
        surface.fadeBackdrop(seconds: duration)
        if !decorated, source.asset.gate != nil, let id = frameID, let frame = model.library.frame(id) {
            var bare = model.openSession(id)?.edit ?? frame.edit
            bare.filmEdge.active = false; bare.dateBack.active = false; bare.watermarks = []
            surface.cropToGate()
            if let lastBare, lastBare.id == id, lastBare.edit == bare { surface.blend(to: lastBare.asset) }
        }
        travel(to: predicted.picture, map: departure?.asset.landingMap ?? departure?.asset.map ?? .identity,
               reverse: false, clip: predicted.canvas)
        CATransaction.commit()
        FilmLabPerfTour.mark("flush flight transaction") { CATransaction.flush() }
        FilmLabMotionFlightProbe.committed()
        // A cold adoption can outlast the flight. Only the opaque shield is visible behind the plate then.
        return true
    }

    /// Seed the animation without constructing a DevelopPane. These are the existing layout owners' numbers:
    /// a fresh DevelopController shows its column; DevelopRegions reserves the info/film strip immediately. The
    /// canvas's measured rect remains authoritative and replaces this estimate with the original time remaining.
    private func predictDestination(_ row: MacImage, source: Endpoint, decorated: Bool, model: AppServices,
                                    room: CGSize) -> (picture: CGRect, canvas: CGRect, map: MaskMatrix) {
        let f = InterfaceScale.current(.padPoints)
        let page = CGSize(width: room.width / f, height: room.height / f)
        let column = WindowLayout.column(width: page.width, columnWidth: PaneDividers.shared.column(in: page.width))
        let strip = MacInfoStrip.height + (MacLibraryBrowser.shared.viewerShown ? FilmStripBar.height : 0)
        let canvas = CGRect(x: column.columnWidth + 1, y: 0, width: column.picture, height: max(page.height - strip, 1))
        var aspect = source.rect.width / max(source.rect.height, 1)
        var landing = source.asset.map
        if let id = row.develop?.frameID, let frame = model.library.frame(id), !frame.isComposite {
            var edit = model.openSession(id)?.edit ?? frame.edit
            if !decorated { edit = model.bareCanvasEdit(frame, edit: edit) }
            let size = (edit.filmEdge.effective ? model.filmEdge(for: frame, edit: edit)?.film : nil)
                ?? frame.displaySizeUnder(edit.pictureGeometry(source: frame.originalSize))
            let base = CGSize(width: size.width, height: size.height)
            let cut = edit.printCrop.onFinished(base).outputSize(for: base)
            if let from = source.asset.imageToSource, let to = model.finishedToSource(frame, edit: edit) {
                let map = from.inverted.after(MaskFrame.view(finished: to, printCrop: edit.printCrop, finishedSize: base))
                if map.m.allSatisfy({ $0.isFinite }) && map.inverted.m.allSatisfy({ $0.isFinite }) { landing = map }
            }
            aspect = max(cut.width / max(cut.height, 1), 0.0001)
        }
        let inset = (12 * 10 / 9 / InterfaceScale.padTarget).rounded()
        let area = CGSize(width: max(canvas.width - 2 * inset, 1), height: max(canvas.height - 2 * inset, 1))
        let fit = area.width / area.height > aspect
            ? CGSize(width: (area.height * aspect).rounded(), height: area.height)
            : CGSize(width: area.width, height: (area.width / aspect).rounded())
        let picture = CGRect(x: canvas.midX - fit.width / 2, y: canvas.midY - fit.height / 2, width: fit.width, height: fit.height)
        let scale = CGAffineTransform(scaleX: f, y: f)
        return (picture.applying(scale), canvas.applying(scale), landing)
    }

    func route(_ route: Route?, model: AppServices) {
        let previous = lastRoute
        lastRoute = route
        if let route {
            guard case .develop(let id) = route else { end(); return }
            if phase == .holdingIn {
                mounted = true; frameID = id
                later(0.5) { $0.fadePage(reason: "destination-mounted") }
                if target?.id == id, target?.ready == true { fadePage(reason: "destination-ready") }
            } else if phase == .flyingOut, Self.libraryRequested {
                return
            } else if phase == .flyingOut, frameID == id, let target {
                let rect = surface?.pictureRect
                let carried = surface?.capturedAsset
                interrupt(); phase = .flyingIn; inward = true; mounted = true
                expectedInAspect = target.rect.width / target.rect.height
                if let carried { departure?.asset = carried }
                if let rect, let departure { surface?.show(departure.asset, at: rect, preserveBackdrop: true) }
                startIn(targetID: id, target: target)
            } else if inward, active, !mounted {
                startIn(targetID: id, target: target?.id == id ? target : nil)
            } else if previous != route, active { end() }
        } else if previous != nil {
            FilmLabColumnEntrance.pending = nil; FilmLabColumnEntrance.ownsPageVeil = false
            if active && !inward { revealLibrary() }
            else if beginOut(model: model) { revealLibrary() }
        }
    }

    private func startIn(targetID: LibraryFrame.ID, target: Target?) {
        frameID = targetID; mounted = true
        // The inward snapshot is already dissolving. A reversed outward flight may still have a fresh one.
        surface?.fadeBackdrop(seconds: duration)
        surface?.fadeShield(seconds: 0.22 * FilmLabFlightOptions.slow)
        libraryOpacity = FilmLabFlightOptions.hold.map { 1 - FilmLabFlightOptions.eased($0) } ?? 0
        if let target {
            reportTarget(id: targetID, rect: target.rect, clip: target.clip, asset: target.asset,
                         ready: target.ready, refreshAsset: target.refreshAsset)
        }
        if phase == .landedWaitingForPicture { waitForCanvas() }
    }

    func reportTarget(id: LibraryFrame.ID, rect: CGRect, clip: CGRect?, asset: FilmLabFlightAsset?, ready: Bool,
                      refreshAsset: @escaping @MainActor () -> FilmLabFlightAsset?) {
        guard rect.flightValid else { return }
        // A kept, edged preview can briefly size the new canvas. Keep the edgeless flight's destination until the
        // aspect agrees (0.2% allows the canvas's point rounding), or the ready picture confirms a different shape.
        // Filter before storing: an unaccepted rect must not later look like an already-applied ready destination.
        if active, inward, phase != .fading, frameID == nil || frameID == id, !ready,
           let expectedInAspect, abs((rect.width / rect.height) / expectedInAspect - 1) > 0.002 {
            FilmLabMotionFlightProbe.retargetSkipped(rect, expectedAspect: expectedInAspect)
            return
        }
        target = Target(id: id, rect: rect, clip: clip, asset: asset, ready: ready, refreshAsset: refreshAsset)
        guard active, inward, mounted, frameID == id, phase != .fading else { return }
        if phase == .holdingIn {
            if asset != nil { fadePage(reason: "destination-picture") }
            return
        }
        if ready, readyAt == nil { readyAt = CACurrentMediaTime(); FilmLabMotionFlightProbe.ready(after: readyAt! - began) }
        let newBare = ready && surface?.croppingGate == true && asset.map { surface?.blend(to: $0) == true } == true
        if newBare || movingUntil == 0 || inDestination?.rect != rect || inDestination?.clip != clip {
            FilmLabMotionFlightProbe.measuredDestination(rect)
            travel(to: rect, map: departure?.asset.landingMap ?? departure?.asset.map ?? .identity, reverse: false, clip: clip)
        } else if phase == .landedWaitingForPicture, ready { fade(reason: "ready") }
    }

    private func travel(to rect: CGRect, map: MaskMatrix, reverse: Bool, clip: CGRect?) {
        motion += 1
        let ticket = motion
        let now = CACurrentMediaTime()
        let remaining: Double
        if movingUntil == 0 || FilmLabFlightOptions.hold != nil { remaining = duration }
        else if !reverse { remaining = max(0.22 * FilmLabFlightOptions.slow, movingUntil - now) }
        else { remaining = max(0.06, movingUntil - now) }
        movingUntil = now + remaining
        if !reverse { inDestination = (rect, clip); phase = .flyingIn }
        if calm {
            // Reduce Motion never interpolates a position, scale, sampling map or column offset.
            surface?.hidePicture()
            surface?.fade(seconds: remaining)
        } else {
            surface?.move(to: rect, map: map, clip: clip, seconds: remaining, reverse: reverse,
                          radius: reverse ? returnDestination?.radius ?? 0 : 0,
                          opacity: reverse ? returnDestination?.opacity ?? 1 : 1)
        }
        // Entering retargets can precede a long render/page update: send those now. Return retargets join the
        // library layout's normal commit; their old-page overlay was already flushed before navigation.
        if mounted && !reverse { CATransaction.flush() }
        FilmLabMotionFlightProbe.destination(rect)
        guard FilmLabFlightOptions.hold == nil else { return }
        later(remaining) { flight in
            guard flight.motion == ticket else { return }
            flight.arrived(ticket: ticket, reverse: reverse, at: rect)
        }
    }

    private func arrived(ticket: Int, reverse: Bool, at rect: CGRect) {
        guard motion == ticket else { return }
        if !calm, let surface, FilmLabMotionFlightProbe.edgeError(surface.pictureRect, rect) > 0.25 {
            // The timer can precede the compositor's last display by one refresh. Do not snap the plate to catch up.
            later(1.0 / 60) { $0.arrived(ticket: ticket, reverse: reverse, at: rect) }
            return
        }
        if reverse, sources[.cell]?.epoch != generation || sources[.cell]?.row != rowID {
            // Keep the plate at its last destination while the lazy grid exchanges cell instances.
            if CACurrentMediaTime() < movingUntil + 0.8 {
                later(1.0 / 60) { $0.arrived(ticket: ticket, reverse: true, at: rect) }
            } else { fade(reason: "cell-unmounted") }
            return
        }
        if let surface { FilmLabMotionFlightProbe.landed(surface.pictureRect, at: rect) }
        if reverse { fade(reason: "returned") }
        else {
            phase = .landedWaitingForPicture
            if mounted { waitForCanvas() }
        }
    }

    private func waitForCanvas() {
        if target?.id == frameID, target?.ready == true { fade(reason: "ready"); return }
        let ticket = motion
        later((surface?.croppingGate == true ? 3.5 : 1.5) * FilmLabFlightOptions.slow) { flight in
            if flight.motion == ticket, flight.phase == .landedWaitingForPicture { flight.fade(reason: "timeout") }
        }
    }

    @discardableResult private func beginOut(model: AppServices) -> Bool {
        let perf = FilmLabPerfTour.begin("prepare return flight")
        defer { FilmLabPerfTour.end(perf) }
        guard !FilmLabFlightOptions.off else {
            end(); FilmLabMotionFlightProbe.baseline("out-fallback"); return false
        }
        if reverseToCell() { return true }
        let mode = MacShellBar.shared.develop?.surface ?? intendedMode
        if calm || active || mockup(mode) {
            return holdPage(inward: false, row: nil, reason: calm ? "reduce-motion" : active ? "interruption" : "export-preview")
        }
        guard let target, MacShellBar.shared.develop.map({ $0.frameID == target.id }) != false,
              let asset = target.asset ?? target.refreshAsset(),
              let row = MacLibraryUI.store(model).images.first(where: { $0.develop?.frameID == target.id }) else {
            return holdPage(inward: false, row: nil, reason: "no-canvas-picture")
        }
        let browser = MacLibraryBrowser.shared
        let wasSelected = browser.selection.contains(row.id)
        defer { browser.selection = [row.id]; browser.focus = row.id }
        guard wasSelected else { return holdPage(inward: false, row: row.id, reason: "no-selection") }
        let rect = target.rect
        // Both captures belong to the stable old page. Taking another window snapshot after show/fadeBackdrop
        // hides the just-prepared flight surface inside its open CA transaction (including its page shield).
        let leavingColumn = surface?.captureColumn(at: columnRect)
        guard surface?.capturePage(excluding: rect.intersection(target.clip ?? rect)) == true else {
            return holdPage(inward: false, row: row.id, reason: "no-page-snapshot")
        }
        interrupt()
        rowID = row.id; frameID = target.id; inward = false; mounted = true; phase = .flyingOut
        began = CACurrentMediaTime(); reverseCanLand = true; libraryOpacity = 0; usesSnapshot = true
        departure = Endpoint(row: row.id, rect: rect, asset: asset, epoch: generation)
        CATransaction.begin()
        surface?.show(asset, at: rect, clip: target.clip, preserveBackdrop: true)
        FilmLabModeMotion.direction = -1 // 图库 is before every editing mode: the old column leaves right.
        surface?.leaveColumn(leavingColumn, calm: calm)
        if calm { surface?.hidePicture() }
        CATransaction.commit(); CATransaction.flush()
        FilmLabMotionFlightProbe.begin("out", source: rect, destination: nil)
        return true
    }

    private func reverseToCell() -> Bool {
        guard inward, phase == .flyingIn || phase == .landedWaitingForPicture,
              let source = departure, let surface, surface.hasPlate,
              MacLibraryBrowser.shared.selection.contains(source.row) else { return false }
        let from = surface.pictureRect
        interrupt()
        surface.turnBack()
        inward = false; phase = .flyingOut; returnDestination = source
        libraryOpacity = 0
        FilmLabMotionFlightProbe.begin("out", source: from, destination: source.rect)
        travel(to: source.rect, map: source.asset.map, reverse: true, clip: source.rect)
        CATransaction.flush()
        return true
    }

    private func mockup(_ mode: WorkspaceMode?) -> Bool {
        let ui = FilmLabExportPurposeUI.shared
        return mode == .export && FeatureFlags.simpleWindow && ui.purpose.isSocial && ui.previewing
    }

    private func holdPage(inward: Bool, row: MacImage.ID?, reason: String) -> Bool {
        let captured = surface?.holdPage() == true
        if !captured { surface?.clear() }
        interrupt()
        rowID = row; frameID = inward ? nil : target?.id; departure = nil
        self.inward = inward; mounted = !inward; usesSnapshot = captured
        libraryOpacity = inward || !captured ? 1 : 0; phase = inward ? .holdingIn : .holdingOut
        CATransaction.flush()
        FilmLabMotionFlightProbe.begin(inward ? "in" : "out", source: .zero, destination: nil, fade: reason)
        if !inward { later(0.5) { $0.fadePage(reason: "page-hold-deadline") } }
        return true
    }

    func destinationPresented(generation ticket: Int, displayTime: CFTimeInterval) {
        guard generation == ticket else { return }
        if phase == .fading {
            if inward || sources[.cell]?.epoch == ticket {
                FilmLabMotionFlightProbe.presentedDestination(at: displayTime)
                finishHandoff()
            }
        }
        else { fadePage(reason: "library-presented") }
    }

    private func fadePage(reason: String) {
        guard phase == .holdingOut || phase == .holdingIn, !returnHoldFading else { return }
        returnHoldFading = true
        let seconds = fadeDuration
        libraryOpacity = inward ? 0 : 1
        surface?.revealPage()
        surface?.fadeBackdrop(seconds: seconds)
        later(seconds) { flight in
            FilmLabMotionFlightProbe.handoff(overlay: .zero, canvas: nil, destination: nil, reason: reason)
            flight.end()
        }
    }

    private func revealLibrary() {
        let browser = MacLibraryBrowser.shared
        // The hidden grid may have been removed by the existing resize policy. Let its reader mount first.
        later(0) { flight in
            var still = Transaction(); still.disablesAnimations = true
            if let row = flight.rowID ?? browser.focus { withTransaction(still) { browser.scrollTarget = row } }
            flight.libraryOpacity = FilmLabFlightOptions.hold.map(FilmLabFlightOptions.eased) ?? 1
            if flight.phase != .holdingOut {
                if flight.surface?.backdropIsFading == true {
                    flight.surface?.fadeShield(seconds: flight.fadeDuration)
                } else { flight.surface?.revealPage() }
                flight.surface?.fadeBackdrop(seconds: flight.duration)
            }
        }
        if phase != .holdingOut {
            later(0.3) { flight in if flight.reverseCanLand { flight.fade(reason: "no-cell-anchor") } }
        }
    }

    func supersede(with mode: WorkspaceMode) {
        Self.libraryRequested = false
        guard active, !inward || intendedMode != mode else { return }
        intendedMode = mode
        if holdPage(inward: true, row: rowID, reason: "superseded") {
            mounted = true; frameID = target?.id
            later(0.5) { $0.fadePage(reason: "mode-mounted") }
        }
    }

    private func fade(reason: String) {
        if phase == .holdingOut || phase == .holdingIn { fadePage(reason: reason); return }
        guard active, phase != .fading, FilmLabFlightOptions.hold == nil else { return }
        motion += 1; phase = .fading
        handoffReason = reason
        if reason == "returned" || inward && mounted {
            // An alternative canvas can disappear altogether during a failed/cancelled open.
            if reason == "timeout", target == nil { later(0.5) { $0.finishHandoff() } }
            return
        }
        finishHandoff()
    }

    private func finishHandoff() {
        guard phase == .fading, let reason = handoffReason else { return }
        handoffReason = nil
        let ticket = motion
        if !inward && reason != "returned" {
            surface?.revealPage()
            surface?.fadeBackdrop(seconds: fadeDuration)
        }
        surface?.fade(seconds: fadeDuration)
        later(fadeDuration) { flight in
            guard flight.motion == ticket else { return }
            let finish = { [weak flight] in
                guard let flight, flight.motion == ticket else { return }
                FilmLabMotionFlightProbe.handoff(overlay: flight.surface?.pictureRect ?? .zero,
                    canvas: flight.target?.rect, destination: flight.inward ? flight.target?.rect : flight.returnDestination?.rect,
                    reason: reason)
                flight.end()
            }
            if let surface = flight.surface { surface.afterShieldFade(finish) } else { finish() }
        }
    }

    private func interrupt() {
        FilmLabMotionFlightProbe.interrupted()
        generation += 1; motion += 1; movingUntil = 0; reverseCanLand = false; returnDestination = nil; expectedInAspect = nil; inDestination = nil
        navigateLink?.invalidate(); navigateLink = nil; handoffReason = nil
        returnHoldFading = false
    }
    func end() {
        let check = FilmLabMotionFlightProbe.enabled && active
        interrupt(); phase = .idle; mounted = false; rowID = nil; frameID = nil
        departure = nil; usesSnapshot = false; surface?.clear()
        if check {
            later(0.08) { flight in
                FilmLabMotionFlightProbe.settled(surface: flight.surface, inLibrary: flight.lastRoute == nil,
                                                  frame: flight.target?.id, hidden: flight.hidesPicture)
            }
        }
    }

    private func later(_ seconds: Double, _ action: @escaping @MainActor (FilmLabMotionFlight) -> Void) {
        let ticket = generation
        Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, self.generation == ticket else { return }
            action(self)
        }
    }
}

// MARK: - one plate, animated by the compositor; the shell never reads its presentation on a display tick

@MainActor final class FilmLabFlightSurface: UIView {
    private let imageStage = UIView()
    private let plate = UIView()
    private let bitmap = UIImageView()
    private let incoming = UIImageView()
    private let gateMask = CAShapeLayer()
    private let revealMask = CAShapeLayer()
    private var alternate: FilmLabFlightAsset?
    private(set) var croppingGate = false
    private var turningBack = false
    private let aperture = CAShapeLayer()
    private var asset: FilmLabFlightAsset?
    private var originRect = CGRect.zero
    private var originClip = CGRect.zero
    private var pageSnapshot: UIView?
    private var pageShield: UIView?
    private var shieldHandoff: (() -> Void)?
    // A superseding navigation also removes this outgoing drawing.
    private var columnSnapshot: UIView?
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false; backgroundColor = .clear; clipsToBounds = true
        imageStage.isUserInteractionEnabled = false; imageStage.layer.mask = aperture
        plate.isUserInteractionEnabled = false; plate.clipsToBounds = true
        plate.layer.anchorPoint = .zero; plate.layer.cornerCurve = .continuous
        bitmap.contentMode = .scaleToFill; bitmap.layer.anchorPoint = .zero
        bitmap.bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        bitmap.layer.position = .zero
        incoming.contentMode = .scaleToFill; incoming.layer.anchorPoint = .zero
        incoming.bounds = bitmap.bounds; incoming.layer.position = .zero
        plate.addSubview(bitmap); plate.addSubview(incoming); imageStage.addSubview(plate); addSubview(imageStage)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        imageStage.frame = bounds; aperture.frame = imageStage.bounds; pageShield?.frame = bounds
        CATransaction.commit()
    }

    /// UIKit's retained snapshot view avoids a bitmap render/decode on the main thread. Crop the window into this
    /// page host (the toolbar remains live), and punch out the departing photograph so it never appears twice.
    /// The shield hides the old live page until SwiftUI can commit its replacement; the snapshot itself fades in CA.
    func capturePage(excluding photograph: CGRect) -> Bool {
        let perf = FilmLabPerfTour.begin("snapshot page")
        defer { FilmLabPerfTour.end(perf) }
        let start = FilmLabSwitchTiming.start()
        defer { FilmLabSwitchTiming.end("snapshot.page", start) }
        if pageSnapshot != nil { return true }
        guard let window, bounds.width > 1, bounds.height > 1 else { return false }
        let hidden = isHidden
        isHidden = true
        let captured = window.snapshotView(afterScreenUpdates: false)
        isHidden = hidden
        guard let captured else { return false }
        installPage(captured, from: window, excluding: photograph)
        return true
    }
    /// Unlike a flight backdrop, the cold return keeps every pixel, with no hole for a separately flying plate.
    /// Include any current overlay when interrupted; reusing its old punched snapshot would hold a stale page.
    func holdPage() -> Bool {
        let start = FilmLabSwitchTiming.start()
        defer { FilmLabSwitchTiming.end("snapshot.hold", start) }
        guard let window, bounds.width > 1, bounds.height > 1,
              let captured = window.snapshotView(afterScreenUpdates: false) else { return false }
        clear()
        columnSnapshot?.removeFromSuperview(); columnSnapshot = nil
        installPage(captured, from: window, excluding: .null)
        isHidden = false
        return true
    }
    private func installPage(_ captured: UIView, from window: UIWindow, excluding photograph: CGRect) {
        let shield = UIView(frame: bounds)
        shield.backgroundColor = UIColor(Theme.background); shield.isUserInteractionEnabled = false
        let page = UIView(frame: bounds)
        page.isUserInteractionEnabled = false; page.clipsToBounds = true
        captured.frame = convert(window.bounds, from: window)
        page.addSubview(captured)
        let cut = CAShapeLayer()
        cut.frame = bounds; cut.fillRule = .evenOdd
        let path = CGMutablePath(); path.addRect(bounds)
        let hole = photograph.intersection(bounds)
        if !hole.isNull { path.addRect(hole) }
        cut.path = path; page.layer.mask = cut
        insertSubview(shield, belowSubview: imageStage)
        insertSubview(page, belowSubview: imageStage)
        pageShield = shield; pageSnapshot = page
    }
    var backdropIsFading: Bool { pageSnapshot?.layer.opacity == 0 }
    func fadeBackdrop(seconds: Double) {
        guard let pageSnapshot, !backdropIsFading else { return }
        let from = (pageSnapshot.layer.presentation() ?? pageSnapshot.layer).opacity
        CATransaction.begin(); CATransaction.setDisableActions(true); pageSnapshot.layer.opacity = 0; CATransaction.commit()
        animate(pageSnapshot.layer, "opacity", from: NSNumber(value: from), to: NSNumber(value: 0), seconds: seconds)
    }
    func fadeShield(seconds: Double) {
        guard let shield = pageShield, shield.layer.opacity != 0 else { return }
        let from = (shield.layer.presentation() ?? shield.layer).opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak shield] in
            Task { @MainActor in
                guard let self, let shield, self.pageShield === shield else { return }
                let finish = self.shieldHandoff
                self.revealPage()
                finish?()
            }
        }
        shield.layer.opacity = 0
        // Begin with the destination's commit, even if laying it out blocks this turn.
        animate(shield.layer, "opacity", from: from, to: Float(0), seconds: seconds, onCommit: true)
        CATransaction.commit()
    }
    func afterShieldFade(_ finish: @escaping () -> Void) {
        if pageShield?.layer.opacity == 0 { shieldHandoff = finish } else { finish() }
    }
    func revealPage() {
        shieldHandoff = nil
        pageShield?.removeFromSuperview(); pageShield = nil
    }

    /// Read the old column before constructing any outgoing overlay. Crop in window coordinates, then put the
    /// retained drawing back in host coordinates; neither the live column nor the photo's geometry is changed.
    func captureColumn(at rect: CGRect?) -> UIView? {
        let start = FilmLabSwitchTiming.start()
        defer { FilmLabSwitchTiming.end("snapshot.column", start) }
        guard !FilmLabModeMotion.still, let rect, rect.flightValid, let window else { return nil }
        let hidden = isHidden
        isHidden = true
        defer { isHidden = hidden }
        guard let column = window.resizableSnapshotView(from: convert(rect, to: window),
                                                       afterScreenUpdates: false, withCapInsets: .zero) else { return nil }
        column.frame = rect
        column.isUserInteractionEnabled = false; column.clipsToBounds = true
        return column
    }
    /// A drawing, not a retained Develop page. Cut it out of the old page's backdrop so a stationary copy cannot
    /// show underneath. Its clock/lifetime is independent of the photo's flight, including --filmlab-mode-slow.
    func leaveColumn(_ column: UIView?, calm: Bool) {
        guard let column else { return }
        columnSnapshot?.removeFromSuperview(); columnSnapshot = column
        insertSubview(column, belowSubview: imageStage)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if let mask = pageSnapshot?.layer.mask as? CAShapeLayer, let old = mask.path {
            let cut = CGMutablePath(); cut.addPath(old); cut.addRect(column.frame)
            mask.path = cut
        }
        let seconds = (calm ? 0.15 : 0.20) * FilmLabModeMotion.slow
        let reach: CGFloat = calm ? 0 : 36 * InterfaceScale.current(.padPoints)
        column.layer.opacity = 0
        column.layer.transform = CATransform3DMakeTranslation(reach, 0, 0)
        CATransaction.commit()
        for (key, from, to) in [("opacity", 1.0, 0.0), ("transform.translation.x", 0.0, Double(reach))] {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = from; animation.toValue = to; animation.duration = seconds
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
            column.layer.add(animation, forKey: key)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self, weak column] in
            guard let self, let column, self.columnSnapshot === column else { return }
            column.removeFromSuperview(); self.columnSnapshot = nil
        }
    }
    var hasPlate: Bool { bitmap.image != nil && !imageStage.isHidden }
    var overlaysGone: Bool {
        bitmap.image == nil && incoming.image == nil && imageStage.isHidden && pageSnapshot == nil && pageShield == nil && columnSnapshot == nil
            && [plate.layer, bitmap.layer, incoming.layer, aperture, gateMask, revealMask].allSatisfy { ($0.animationKeys() ?? []).isEmpty }
    }
    func hidePicture() { imageStage.isHidden = true }
    var pictureRect: CGRect {
        let p = plate.layer.presentation() ?? plate.layer
        return CGRect(origin: p.position, size: p.bounds.size)
    }
    /// Window points, same space as the stress canvas markers. The plate and the moving aperture both clip the bitmap.
    var stressPaintedRect: CGRect? {
        guard let window, !imageStage.isHidden, bitmap.image != nil else { return nil }
        let p = plate.layer.presentation() ?? plate.layer
        guard FilmLabStressMark.opacity(of: bitmap.layer) > 0.01 else { return nil }
        let clip = (aperture.presentation() ?? aperture).path?.boundingBoxOfPath ?? bounds
        let b = bitmap.layer.presentation() ?? bitmap.layer
        let mask = gateMask.presentation() ?? gateMask
        let gated = croppingGate && (mask.backgroundColor?.alpha ?? 1) < 0.01
        var ink = b.convert(gated ? mask.path?.boundingBoxOfPath ?? b.bounds : b.bounds, to: p)
        let top = incoming.layer.presentation() ?? incoming.layer
        if incoming.image != nil, top.opacity > 0.01 {
            let aperture = (revealMask.presentation() ?? revealMask).path?.boundingBoxOfPath
            ink = ink.union(top.convert(incoming.layer.mask == nil ? top.bounds : aperture ?? top.bounds, to: p))
        }
        let pixels = ink.offsetBy(dx: pictureRect.minX, dy: pictureRect.minY)
        let shown = pictureRect.intersection(clip).intersection(pixels)
        return shown.isEmpty ? nil : convert(shown, to: window)
    }
    var capturedAsset: FilmLabFlightAsset? {
        guard var asset else { return nil }
        let t = (bitmap.layer.presentation() ?? bitmap.layer).transform
        let size = pictureRect.size
        guard size.width > 0, size.height > 0 else { return asset }
        let fromBitmap = MaskMatrix([Double(t.m11 / size.width), Double(t.m21 / size.width), Double(t.m41 / size.width),
            Double(t.m12 / size.height), Double(t.m22 / size.height), Double(t.m42 / size.height),
            Double(t.m14), Double(t.m24), Double(t.m44)])
        let map = fromBitmap.inverted
        if map.m.allSatisfy({ $0.isFinite }) { asset.map = map }
        return asset
    }

    func show(_ asset: FilmLabFlightAsset, at rect: CGRect, clip: CGRect? = nil, radius: CGFloat = 0,
              opacity: Float = 1, preserveBackdrop: Bool = false) {
        columnSnapshot?.removeFromSuperview(); columnSnapshot = nil
        clear(preserveBackdrop: preserveBackdrop); isHidden = false; imageStage.isHidden = false
        // The plate draws the picture's twin for the screen where it carries one (`DisplayPicture`), as the canvas does.
        bitmap.image = DisplayPicture.drawn(asset.image); self.asset = asset
        originRect = rect; originClip = clip ?? bounds
        CATransaction.begin(); CATransaction.setDisableActions(true)
        aperture.frame = bounds
        plate.layer.cornerRadius = radius; plate.layer.opacity = opacity
        plate.layer.position = rect.origin; plate.bounds = CGRect(origin: .zero, size: rect.size)
        bitmap.layer.transform = transform(asset.map, size: rect.size)
        aperture.path = CGPath(rect: clip ?? bounds, transform: nil)
        CATransaction.commit()
        layoutIfNeeded()
        if FilmLabMotionFlightProbe.enabled { FilmLabMotionFlightProbe.attachMarker(to: plate.layer, at: .zero) }
    }
    private func outline(_ map: MaskMatrix) -> CGPath {
        let path = CGMutablePath()
        path.move(to: map.apply(.zero))
        for p in [CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)] {
            path.addLine(to: map.apply(p))
        }
        path.closeSubpath()
        return path
    }

    func cropToGate() {
        guard let gate = asset?.gate else { return }
        croppingGate = true
        gateMask.frame = bitmap.bounds
        gateMask.contentsScale = 1024 // The bitmap's unit square scales up to canvas size.
        gateMask.path = outline(gate)
        gateMask.backgroundColor = UIColor.white.cgColor
        bitmap.layer.mask = gateMask
        plate.backgroundColor = UIColor(Theme.well)
    }

    @discardableResult func blend(to next: FilmLabFlightAsset) -> Bool {
        guard !turningBack else { return false }
        if let alternate {
            // Keep an already registered bare render on top until the live canvas takes it.
            if croppingGate || alternate.identity == next.identity { return false }
        } else if next.identity == asset?.identity { return false }
        if alternate == nil { incoming.layer.opacity = 0 }
        alternate = next
        incoming.image = DisplayPicture.drawn(next.image)
        if croppingGate, let a = asset?.imageToSource, let b = next.imageToSource, let gate = asset?.gate {
            revealMask.frame = incoming.bounds; revealMask.contentsScale = 1024
            revealMask.path = outline(b.inverted.after(a).after(gate))
            incoming.layer.mask = revealMask
        }
        return true
    }

    func turnBack() { turningBack = true }

    func move(to rect: CGRect, map: MaskMatrix, clip: CGRect?, seconds: Double, reverse: Bool,
              radius: CGFloat, opacity: Float) {
        let holding = FilmLabFlightOptions.hold != nil
        let moving = !holding && plate.layer.animation(forKey: "position") != nil
        let p = moving ? plate.layer.presentation() ?? plate.layer : plate.layer
        let from = holding ? originRect : CGRect(origin: p.position, size: p.bounds.size)
        let fromRadius = p.cornerRadius, fromOpacity = p.opacity
        let fromMap = holding ? transform(asset?.map ?? .identity, size: from.size)
            : ((moving ? bitmap.layer.presentation() : nil) ?? bitmap.layer).transform
        let fromClip = holding ? originClip : ((moving ? aperture.presentation() : nil) ?? aperture).path?.boundingBoxOfPath ?? bounds
        let toMap = transform(map, size: rect.size), toClip = clip ?? bounds
        let dx = rect.midX - from.midX, dy = rect.midY - from.midY
        let bend: CGFloat = reverse ? -0.045 : 0.045

        // Unit step of a zero-velocity underdamped oscillator, ω = 2π / response.
        // The 61 evenly spaced time samples share one compositor clock. Keep the centre, aperture and
        // pixel map inside their endpoint domain through the spring's small overshoot.
        let response = reverse ? 0.55 : 0.50, damping = reverse ? 0.82 : 0.85
        let omega = 2 * Double.pi / response, beta = sqrt(1 - damping * damping)
        func step(_ t: Double) -> Double {
            let angle = omega * beta * t
            return 1 - exp(-damping * omega * t) * (cos(angle) + damping / beta * sin(angle))
        }
        // Retarget from the presented plate over the remaining part of the same spring. Once inside
        // its overshoot, a newly moved target needs a fresh short correction instead of a near-zero divisor.
        let final = step(response)
        let elapsed = moving ? max(0, 1 - seconds / (response * FilmLabFlightOptions.slow)) : 0
        let first = step(response * elapsed) < 0.95 ? elapsed : 0
        let initial = step(response * first)
        let progress = (0...60).map { i -> CGFloat in
            if i == 60 { return 1 }
            let time = first + (1 - first) * Double(i) / 60
            return CGFloat((step(response * time) - initial) / (final - initial))
        }
        let start = CACurrentMediaTime()
        func sample(_ layer: CALayer, _ key: String, _ value: (CGFloat) -> Any) {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = progress.map(value)
            animation.duration = seconds
            animation.beginTime = layer.convertTime(start, from: nil)
            animation.calculationMode = .linear
            if let hold = FilmLabFlightOptions.hold { animation.speed = 0; animation.timeOffset = seconds * hold }
            layer.add(animation, forKey: key)
        }
        func box(_ a: CGRect, _ b: CGRect, _ progress: CGFloat) -> CGRect {
            let q = min(progress, 1), arc = 4 * q * (1 - q) * bend
            return CGRect(x: a.minX + (b.minX - a.minX) * q - dy * arc,
                          y: a.minY + (b.minY - a.minY) * q + dx * arc,
                          width: a.width + (b.width - a.width) * q, height: a.height + (b.height - a.height) * q)
        }
        // Only scale settles past the endpoint. Keep its centre fixed and the independent aperture on the cell.
        func settledScale(_ q: CGFloat) -> CGFloat {
            1 + (reverse ? -1 : 1) * min(0.005, max(0, q - 1) / 2)
        }
        func plateBox(_ q: CGFloat) -> CGRect {
            let r = box(from, rect, q), d = (1 - settledScale(q)) / 2
            return r.insetBy(dx: r.width * d, dy: r.height * d)
        }
        let components: [WritableKeyPath<CATransform3D, CGFloat>] = [
            \.m11, \.m12, \.m14, \.m21, \.m22, \.m24, \.m41, \.m42, \.m44
        ]
        CATransaction.begin(); CATransaction.setDisableActions(true)
        plate.layer.position = rect.origin; plate.bounds = CGRect(origin: .zero, size: rect.size)
        bitmap.layer.transform = toMap; aperture.path = CGPath(rect: toClip, transform: nil)
        plate.layer.cornerRadius = radius; plate.layer.opacity = opacity
        sample(plate.layer, "position") { NSValue(cgPoint: plateBox($0).origin) }
        sample(plate.layer, "bounds") { NSValue(cgRect: CGRect(origin: .zero, size: plateBox($0).size)) }
        sample(aperture, "path") { CGPath(rect: box(fromClip, toClip, $0), transform: nil) }
        func bitmapTransform(_ q: CGFloat) -> CATransform3D {
            var value = fromMap
            for key in components { value[keyPath: key] += (toMap[keyPath: key] - fromMap[keyPath: key]) * min(q, 1) }
            let scale = settledScale(q)
            value.m11 *= scale; value.m21 *= scale; value.m41 *= scale
            value.m12 *= scale; value.m22 *= scale; value.m42 *= scale
            return value
        }
        sample(bitmap.layer, "transform") { NSValue(caTransform3D: bitmapTransform($0)) }
        if croppingGate {
            let alpha = (gateMask.presentation() ?? gateMask).backgroundColor?.alpha ?? 1
            let end: CGFloat = turningBack ? 1 : 0
            gateMask.backgroundColor = UIColor(white: 1, alpha: end).cgColor
            sample(gateMask, "backgroundColor") { q in
                UIColor(white: 1, alpha: alpha + (end - alpha) * min(1, q)).cgColor
            }
        }
        if let alternate {
            let initialAlpha = (incoming.layer.presentation() ?? incoming.layer).opacity
            let endAlpha: Float = turningBack ? 0 : 1
            let registration = asset?.imageToSource.flatMap { primary in
                alternate.imageToSource.map { $0.inverted.after(primary) }
            }
            let relative = registration.map { transform($0, size: CGSize(width: 1, height: 1)) }
            func incomingTransform(_ q: CGFloat) -> CATransform3D {
                if let relative { return CATransform3DConcat(relative, bitmapTransform(q)) }
                return transform(alternate.map, size: plateBox(q).size)
            }
            incoming.layer.transform = incomingTransform(1); incoming.layer.opacity = endAlpha
            sample(incoming.layer, "transform") { NSValue(caTransform3D: incomingTransform($0)) }
            // A correction to an already-moving plate must continue the dissolve from its visible alpha.
            sample(incoming.layer, "opacity") { q in
                let mix = reverse && !turningBack && initialAlpha == 0 ? max(0, (min(q, 1) - 0.6) / 0.4) : min(q, 1)
                return NSNumber(value: initialAlpha + (endAlpha - initialAlpha) * Float(mix))
            }
            if incoming.layer.mask === revealMask, !turningBack, let old = (revealMask.presentation() ?? revealMask).path {
                let end = outline(.identity)
                // Matching quadrilaterals, sampled on the same spring as the photo. Keep registered pixels
                // fixed and open the photographed gate to expose the newly available bare negative.
                var points: [CGPoint] = []
                old.applyWithBlock { element in
                    if element.pointee.type != .closeSubpath { points.append(element.pointee.points[0]) }
                }
                let unit = [CGPoint.zero, CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
                revealMask.path = end
                if points.count == unit.count {
                    sample(revealMask, "path") { q in
                        let path = CGMutablePath()
                        for (i, p) in points.enumerated() {
                            let point = CGPoint(x: p.x + (unit[i].x - p.x) * min(q, 1), y: p.y + (unit[i].y - p.y) * min(q, 1))
                            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
                        }
                        path.closeSubpath()
                        return path
                    }
                }
            }
        }
        func cellMix(_ q: CGFloat) -> CGFloat {
            let t = reverse ? min(1, max(0, (q - 0.7) / 0.3)) : min(1, q / 0.3)
            return t * t * (3 - 2 * t)
        }
        sample(plate.layer, "cornerRadius") { NSNumber(value: Double(fromRadius + (radius - fromRadius) * cellMix($0))) }
        sample(plate.layer, "opacity") { NSNumber(value: fromOpacity + (opacity - fromOpacity) * Float(cellMix($0))) }
        CATransaction.commit()
    }
    func fade(seconds: Double) {
        let from = (plate.layer.presentation() ?? plate.layer).opacity
        CATransaction.begin(); CATransaction.setDisableActions(true); plate.layer.opacity = 0; CATransaction.commit()
        animate(plate.layer, "opacity", from: NSNumber(value: from), to: NSNumber(value: 0), seconds: seconds)
    }
    func clear(preserveBackdrop: Bool = false) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        plate.layer.removeAllAnimations(); bitmap.layer.removeAllAnimations(); aperture.removeAllAnimations()
        incoming.layer.removeAllAnimations(); incoming.image = nil; alternate = nil
        gateMask.removeAllAnimations(); revealMask.removeAllAnimations()
        bitmap.layer.mask = nil; incoming.layer.mask = nil; plate.backgroundColor = .clear
        croppingGate = false; turningBack = false
        bitmap.image = nil; asset = nil
        columnSnapshot?.removeFromSuperview(); columnSnapshot = nil
        plate.layer.transform = CATransform3DIdentity
        bitmap.layer.transform = CATransform3DIdentity
        imageStage.isHidden = true
        if !preserveBackdrop {
            pageSnapshot?.layer.removeAllAnimations(); pageSnapshot?.removeFromSuperview(); pageSnapshot = nil
            revealPage()
        }
    }
    private func animate(_ layer: CALayer, _ key: String, from: Any, to: Any, seconds: Double, onCommit: Bool = false) {
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = from; a.toValue = to; a.duration = seconds
        if !onCommit { a.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) }
        a.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.6, 0.35, 1)
        if let hold = FilmLabFlightOptions.hold { a.speed = 0; a.timeOffset = seconds * hold }
        layer.add(a, forKey: key)
    }
    private func transform(_ map: MaskMatrix, size: CGSize) -> CATransform3D {
        let m = map.inverted.m
        var t = CATransform3DIdentity
        t.m11 = CGFloat(m[0]) * size.width; t.m21 = CGFloat(m[1]) * size.width; t.m41 = CGFloat(m[2]) * size.width
        t.m12 = CGFloat(m[3]) * size.height; t.m22 = CGFloat(m[4]) * size.height; t.m42 = CGFloat(m[5]) * size.height
        t.m14 = CGFloat(m[6]); t.m24 = CGFloat(m[7]); t.m44 = CGFloat(m[8])
        return t
    }
}

private struct FilmLabFlightPlate: UIViewRepresentable {
    let flight: FilmLabMotionFlight
    func makeUIView(context: Context) -> FilmLabFlightSurface {
        let view = FilmLabFlightSurface(frame: .zero); flight.surface = view; return view
    }
    func updateUIView(_ uiView: FilmLabFlightSurface, context: Context) {}
}

private struct FilmLabFlightHost: ViewModifier {
    let develop: Route?
    let model: AppServices
    @State private var flight = FilmLabMotionFlight()
    @Environment(\.accessibilityReduceMotion) private var reduce
    func body(content: Content) -> some View {
        content
            .environment(\.filmLabFlight, flight)
            .overlay { if !FilmLabFlightOptions.off { FilmLabFlightPlate(flight: flight).allowsHitTesting(false).accessibilityHidden(true) } }
            .coordinateSpace(name: FilmLabMotionFlight.space)
            .onAppear {
                FilmLabMotionFlight.current = flight; flight.reduce = reduce
                flight.route(develop, model: model)
                FilmLabMotionFlightProbe.startIfAsked(model: model)
                FilmLabPerfTour.startIfAsked(model: model)
            }
            .onChange(of: develop) { _, now in
                if now == nil { MacDevelopOpening.cancelPending() }
                flight.route(now, model: model)
            }
            .onChange(of: reduce) { _, now in
                flight.reduce = now
                if flight.active, flight.phase != .holdingOut, flight.phase != .holdingIn { flight.end() }
            }
            .onChange(of: MacShellBar.shared.develop?.surface) { previous, now in
                if previous == .develop, now != .develop { MacDevelopOpening.cancelPending() }
                if previous != nil, let now, flight.inward, flight.mounted, develop != nil {
                    flight.supersede(with: now)
                }
            }
            .onDisappear {
                flight.end()
                if FilmLabMotionFlight.current === flight {
                    MacDevelopOpening.cancelPending()
                    FilmLabMotionFlight.current = nil
                }
            }
    }
}

private struct FilmLabFlightLibrary: ViewModifier {
    let inDevelop: Bool
    let motion: Animation?
    @Environment(\.filmLabFlight) private var flight
    func body(content: Content) -> some View {
        let owns = flight?.ownsTransition == true
        let snapshot = owns && flight?.usesSnapshot == true
        let opacity = snapshot ? (inDevelop ? 0.0 : 1.0) : (owns ? (flight?.libraryOpacity ?? 1) : (inDevelop ? 0 : 1))
        if FilmLabFlightOptions.off {
            content.animation(inDevelop ? nil : motion) { $0.opacity(inDevelop ? 0 : 1) }
        } else {
            // Scope the animation to drawing. A value animation here would also animate a simultaneous scroll/resize.
            content.compositingGroup()
                .background {
                    FilmLabLibraryPresentation(flight: flight,
                        generation: !inDevelop && flight?.phase == .holdingOut ? flight?.generation : nil)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                .animation(snapshot ? nil : owns ? (FilmLabFlightOptions.hold == nil ? FilmLabFlightOptions.animation(seconds: flight?.duration ?? 0.38) : nil)
                           : (inDevelop ? nil : motion)) { $0.opacity(opacity) }
                .zIndex(owns && flight?.inward == true ? 2 : 0)
        }
    }
}

/// Armed by the library's own view update, not the route observer or a thumbnail cache lookup. A display-link
/// callback precedes presentation: skip its first callback, then release on the main queue after the next one.
/// This gives the newly visible library a committed display opportunity beneath the opaque page drawing. It is
/// not a GPU/decode fence; the independent 0.5 s deadline also covers an unmounted library or a paused display.
private struct FilmLabLibraryPresentation: UIViewRepresentable {
    let flight: FilmLabMotionFlight?
    let generation: Int?
    func makeUIView(context: Context) -> Receipt { Receipt() }
    func updateUIView(_ view: Receipt, context: Context) { view.arm(flight, generation: generation) }
    static func dismantleUIView(_ view: Receipt, coordinator: ()) { view.stop() }

    final class Receipt: UIView {
        private weak var flight: FilmLabMotionFlight?
        private var generation: Int?
        private var link: CADisplayLink?
        private var ticks = 0
        func arm(_ flight: FilmLabMotionFlight?, generation: Int?) {
            self.flight = flight
            guard self.generation != generation else { return }
            stop(); self.generation = generation
            startIfMounted()
        }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { stop() } else { startIfMounted() }
        }
        private func startIfMounted() {
            guard window != nil, generation != nil, link == nil else { return }
            ticks = 0
            let display = CADisplayLink(target: self, selector: #selector(presented(_:)))
            display.add(to: .main, forMode: .common)
            link = display
        }
        @objc private func presented(_ display: CADisplayLink) {
            guard window != nil else { stop(); return }
            ticks += 1
            guard ticks >= 2, let ticket = generation else { return }
            let displayTime = display.timestamp
            stop()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, self.generation == ticket else { return }
                self.flight?.destinationPresented(generation: ticket, displayTime: displayTime)
            }
        }
        func stop() { link?.invalidate(); link = nil }
    }
}

private struct FilmLabFlightVeil: ViewModifier {
    @Environment(\.filmLabFlight) private var flight
    func body(content: Content) -> some View { content.opacity(flight?.ownsTransition == true ? 0 : 1) }
}

private struct FilmLabFlightReading: Equatable {
    let rect: CGRect
    let image: ObjectIdentifier?
    let stamp: String?
    let generation: Int
    let inLibrary: Bool
    var clip: CGRect? = nil

    // A LazyVGrid can retain a cell outside its scroll viewport but still inside the page host.
    static func sourceRect(_ geo: GeometryProxy, role: FilmLabFlightSourceRole, size: CGSize?) -> CGRect {
        let local = CGRect(origin: .zero, size: geo.size)
        if role == .cell, let viewport = geo.bounds(of: .scrollView(axis: .vertical)),
           !viewport.insetBy(dx: -0.5, dy: -0.5).contains(size.map { local.flightFit($0) } ?? local) { return .null }
        let box = geo.frame(in: .named(FilmLabMotionFlight.space))
        return size.map { box.flightFit($0) } ?? box
    }
}

private struct FilmLabFlightSource: ViewModifier {
    let row: MacImage
    let role: FilmLabFlightSourceRole
    let enabled: Bool
    @Environment(\.filmLabFlight) private var flight
    @State private var owner = UUID()
    @Environment(\.flightPreview) private var preview
    @Environment(AppServices.self) private var model
    @Environment(AppRouter.self) private var router
    func body(content: Content) -> some View {
        let chosen = enabled && flight != nil && !FilmLabFlightOptions.off && (role != .preview || preview)
        let hidden = chosen && role == .cell && flight?.hidesPicture == true && flight?.rowID == row.id
        // end() advances the generation even when the kept cell's bitmap and bounds stay identical.
        let epoch = chosen ? flight?.generation ?? 0 : 0
        let inLibrary = chosen && MacShellPath.develop(router.path) == nil
        content
            .environment(\.flightSource, chosen ? FilmLabFlightSourceContext(row: row, role: role) : nil)
            .background {
                if FilmLabSwitchStress.enabled, role == .preview, preview, let id = row.develop?.frameID,
                   let kept = model.library.frame(id) {
                    let shown = MacShownFrame.of(kept, model: model)
                    FilmLabStressMark(.libraryPicture, frame: id, row: row.id, image: shown.shownDevelop?.picture ?? shown.picture)
                }
            }
            .backgroundPreferenceValue(FilmLabFlightPixels.self) { drawn in
                if chosen {
                    let frame = drawn?.frame ?? row.develop.flatMap { model.library.frame($0.frameID) }
                        .map { MacShownFrame.of($0, model: model) }
                    let asset: FilmLabFlightAsset? = if let drawn, drawn.picture == nil {
                        FilmLabFlightAsset(image: drawn.image)
                    } else {
                        frame.flatMap { FilmLabFlightAsset.cached(frame: $0, edit: $0.edit, model: model, drawn: drawn) }
                    }
                    if role == .cell, row.id == flight?.rowID, flight?.inward == false, flight?.phase == .fading {
                        FilmLabLibraryPresentation(flight: flight, generation: flight?.generation)
                    }
                    if FilmLabMotionFlightProbe.enabled, role == .cell, asset != nil {
                        FilmLabStressMark(.libraryPicture, row: row.id, slot: -1)
                    }
                    Color.clear.onGeometryChange(for: FilmLabFlightReading.self) { geo in
                        let box = FilmLabFlightReading.sourceRect(geo, role: role, size: asset.map { $0.displaySize ?? $0.image.size })
                        return FilmLabFlightReading(rect: box, image: asset?.identity,
                            stamp: frame?.shownDevelop?.stamp, generation: epoch, inLibrary: inLibrary)
                    } action: { reading in
                        guard let flight, reading.inLibrary, reading.generation == flight.generation else { return }
                        guard let asset else {
                            flight.forgetSource(row.id, role: role, owner: owner)
                            return
                        }
                        flight.reportSource(row, role: role, rect: reading.rect, asset: asset,
                                            epoch: reading.generation, inLibrary: reading.inLibrary, owner: owner)
                    }
                    .onDisappear { flight?.forgetSource(row.id, role: role, owner: owner) }
                }
            }
            .animation(nil) { $0.opacity(hidden ? 0 : 1) }
    }
}

private struct FilmLabFlightBitmap: ViewModifier {
    let image: UIImage?
    let picture: PictureRef?
    @Environment(\.flightSource) private var source
    func body(content: Content) -> some View {
        content
            .preference(key: FilmLabFlightPixels.self, value: source == nil ? nil : image.map { .init(image: $0, picture: picture) })
            .background {
                if FilmLabSwitchStress.enabled, picture == nil, let source, source.role == .preview, let image, image.size.height > 0 {
                    FilmLabStressMark(.libraryPicture, row: source.row.id, aspect: image.size.width / image.size.height)
                }
            }
    }
}

private struct FilmLabFlightTarget: ViewModifier {
    let frame: LibraryFrame
    let edit: FrameEdit
    let developed: DevelopedPicture?
    let original: Bool
    let standIn: Bool
    let enabled: Bool
    let canvas: CGRect
    @Environment(\.filmLabFlight) private var flight
    @Environment(AppServices.self) private var model
    @State private var receipt: FilmLabFlightReading?
    @State private var revealedPicture: PictureRef?
    private func pictureResolver() -> @MainActor () -> FilmLabFlightAsset? {
        // Keep the recipe, not this modifier/environment (which owns flight). The weak model avoids retaining
        // the app through the last target after the Develop page has gone away.
        { [weak model, frame, edit, developed, original] in
            guard let model else { return nil }
            return FilmLabFlightAsset.canvas(frame: frame, edit: edit, developed: developed, original: original, model: model)
        }
    }
    func body(content: Content) -> some View {
        if enabled, let flight, !FilmLabFlightOptions.off {
            let resolve = pictureResolver()
            let asset = FilmLabPerfTour.mark("resolve flight bitmap") { FilmLabSwitchTiming.measure("flight.canvasImage", resolve) }
            let made = developed ?? frame.shownDevelop
            let ready = !original && !standIn && made != nil && asset != nil && (developed != nil || edit.filmEdge.active == frame.edit.filmEdge.active)
                && (!flight.active || !flight.inward || model.openSession(frame.id)?.isCatchingUp != true)
            let hidden = flight.hidesPicture && (flight.frameID == nil || flight.frameID == frame.id)
            content
                .id(revealedPicture)
                .transition(.identity)
                .background {
                    if FilmLabMotionFlightProbe.enabled, asset != nil {
                        FilmLabStressMark(.picture, frame: frame.id, slot: -1)
                    }
                }
                .onGeometryChange(for: FilmLabFlightReading.self) { geo in
                    FilmLabFlightReading(rect: geo.frame(in: .named(FilmLabMotionFlight.space)), image: asset?.identity,
                        stamp: "\(made?.stamp ?? "")|\(asset?.map.key ?? "")|\(ready)", generation: flight.generation, inLibrary: false, clip: canvas)
                } action: { reading in
                    // This is the scoped canvas identity specified by phase B, not a GPU/presentation fence.
                    receipt = reading
                    flight.reportTarget(id: frame.id, rect: reading.rect, clip: reading.clip, asset: asset,
                                        ready: false, refreshAsset: resolve)
                }
                .task(id: receipt) {
                    guard let receipt else { return }
                    // Let the normal FramePicture task consume the in-memory image. No new decode or pipeline hook.
                    await Task.yield()
                    guard !Task.isCancelled, receipt.generation == flight.generation else { return }
                    if ready, let asset {
                        flight.rememberBare(asset, frame: frame, edit: edit)
                        if flight.inward, flight.hidesPicture {
                            // FramePicture normally retains its previous decode. A flight already has this
                            // picture in memory, so mount it directly under the opaque plate.
                            revealedPicture = made?.picture
                        }
                    }
                    flight.reportTarget(id: frame.id, rect: receipt.rect, clip: receipt.clip, asset: asset,
                                        ready: ready, refreshAsset: resolve)
                }
                .animation(nil) { $0.opacity(hidden ? 0 : 1) }
                .background {
                    if flight.inward, flight.phase == .fading, flight.frameID == frame.id {
                        FilmLabLibraryPresentation(flight: flight, generation: flight.generation)
                    }
                }
        } else { content }
    }
}

/// The owner adds this to PadDevelopPage's column Group, before `.padPart(.controls)`. Only drawing moves; the
/// DevelopRegions proposal is final from the first frame. Kept here so that session can add exactly one line.
private struct FilmLabFlightColumn: ViewModifier {
    let enabled: Bool
    @Environment(\.filmLabFlight) private var flight
    @State private var appeared = false
    func body(content: Content) -> some View {
        let arriving = enabled && flight?.ownsTransition == true && flight?.inward == true
        let amount = arriving ? (appeared ? (flight?.libraryOpacity ?? 0) : 1) : 0
        // One structure whatever `enabled` says (it follows the mode): an `if` here gave the whole column a new identity
        // on every switch into or out of 冲洗, so it was made again and none of its parts could move (2026-11-27).
        content.compositingGroup()
            .animation(FilmLabFlightOptions.hold == nil ? FilmLabFlightOptions.animation(seconds: flight?.duration ?? 0.38) : nil) {
                $0.opacity(1 - amount).offset(x: flight?.calm == true ? 0 : 28 * CGFloat(amount))
            }
            .onAppear { appeared = true }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(FilmLabMotionFlight.space)) } action: {
                flight?.columnRect = $0
            }
            .onDisappear { flight?.columnRect = nil }
    }
}

extension View {
    func filmLabFlightHost(develop: Route?, model: AppServices) -> some View { modifier(FilmLabFlightHost(develop: develop, model: model)) }
    func filmLabFlightLibrary(inDevelop: Bool, motion: Animation?) -> some View { modifier(FilmLabFlightLibrary(inDevelop: inDevelop, motion: motion)) }
    func filmLabFlightVeil() -> some View { modifier(FilmLabFlightVeil()) }
    func filmLabFlightPreviewSource() -> some View {
        environment(\.flightPreview, true).background {
            if FilmLabSwitchStress.enabled { FilmLabStressMark(.libraryViewer) }
        }
    }
    func filmLabFlightSource(_ row: MacImage, role: FilmLabFlightSourceRole, enabled: Bool = true) -> some View {
        modifier(FilmLabFlightSource(row: row, role: role, enabled: enabled))
    }
    func filmLabFlightBitmap(_ image: UIImage?, picture: PictureRef? = nil) -> some View {
        modifier(FilmLabFlightBitmap(image: image, picture: picture))
    }
    @ViewBuilder func filmLabFlightTarget(frame: LibraryFrame, edit: FrameEdit, developed: DevelopedPicture?, original: Bool, standIn: Bool, enabled: Bool, canvas: CGRect) -> some View {
        let source = enabled && developed == nil && !original ? FilmLabCanvasSource(frame: frame, edit: edit) : nil
        let target = environment(\.filmLabCanvasSource, standIn ? nil : source)
            .overlay {
                // The edge morph samples its *edged* bitmap at the film gate. An uncut camera thumbnail
                // belongs above that drawing, in the bare destination rect, not inside its gate transform.
                if standIn, !edit.filmEdge.effective, let source, let kept = frame.shownDevelop,
                   ThumbnailStore.shared.cachedAny(kept.picture) == nil,
                   ThumbnailStore.shared.cachedAny(frame.picture) != nil {
                    GeometryReader { geo in
                        DevelopedFrameView(frame: source.cameraFrame, edit: edit, pointSize: max(geo.size.width, geo.size.height))
                    }
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .modifier(FilmLabFlightTarget(frame: frame, edit: edit, developed: developed, original: original, standIn: standIn, enabled: enabled, canvas: canvas))
        if FilmLabPerfTour.enabled && enabled && !original {
            target.environment(\.filmLabPerfFrame, frame.id)
        } else { target }
    }
    func filmLabFlightColumn(enabled: Bool = true) -> some View { modifier(FilmLabFlightColumn(enabled: enabled)) }
}

private extension CGRect {
    var flightValid: Bool { !isNull && !isInfinite && [minX, minY, width, height].allSatisfy { $0.isFinite } && width > 1 && height > 1 }
    func flightFit(_ size: CGSize) -> CGRect {
        let scale = min(width / max(size.width, 1), height / max(size.height, 1))
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: midX - fitted.width / 2, y: midY - fitted.height / 2, width: fitted.width, height: fitted.height)
    }
}
