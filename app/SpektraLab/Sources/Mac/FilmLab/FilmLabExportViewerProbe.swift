// SwiftUI geometry owns flight coordinates. The legacy transparent UIKit probes remain for identity and diagnostics.
import SwiftUI
import UIKit

/// An axis-aligned reference box expressed in its own units and in the shared SwiftUI root's .global.
/// interfaceScaled uses a uniform scaleEffect, so the measured WIDTH ratio applies to both axes.
struct FilmLabExportCoordinateSpace: Equatable {
    var local: CGRect
    var global: CGRect
    var toGlobalScale: CGFloat? {
        guard local.width > 0, global.width > 0, local.height > 0, global.height > 0 else { return nil }
        return global.width / local.width
    }
    func toGlobal(_ rect: CGRect) -> CGRect? {
        FilmLabExportGeometry.map(rect, from: local, to: global)
    }
    func fromGlobal(_ rect: CGRect) -> CGRect? {
        FilmLabExportGeometry.map(rect, from: global, to: local)
    }
}

struct FilmLabExportPageCoordinates: Equatable {
    var frameID: LibraryFrame.ID
    var space: FilmLabExportCoordinateSpace
}

/// These are DevelopCanvas.fitSize's point rounding and inset, including the finished film canvas's aspect.
enum FilmLabExportGeometry {
    static func map(_ rect: CGRect, from source: CGRect, to target: CGRect) -> CGRect? {
        guard source.width > 0, target.width > 0, source.height > 0, target.height > 0,
              [rect.minX, rect.minY, rect.width, rect.height, source.minX, source.minY,
               source.width, target.minX, target.minY, target.width].allSatisfy({ $0.isFinite }) else { return nil }
        let scale = target.width / source.width
        return CGRect(x: target.minX + (rect.minX - source.minX) * scale,
                      y: target.minY + (rect.minY - source.minY) * scale,
                      width: rect.width * scale, height: rect.height * scale)
    }

    static func fit(in bounds: CGRect, aspect: CGFloat) -> CGRect {
        let inset = (12 * 10 / 9 / InterfaceScale.padTarget).rounded()
        let area = CGSize(width: max(bounds.width - 2 * inset, 1), height: max(bounds.height - 2 * inset, 1))
        let a = max(aspect, 0.0001)
        let size = area.width / max(area.height, 1) > a
            ? CGSize(width: (area.height * a).rounded(), height: area.height)
            : CGSize(width: area.width, height: (area.width / a).rounded())
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    static func flight(from: CGRect, to: CGRect, phase: Double, lift: CGFloat) -> CGRect {
        let e = WelcomeMotion.ease(.inOut, min(1, max(0, phase)))
        let size = CGSize(width: WelcomeMotion.lerp(from.width, to.width, e), height: WelcomeMotion.lerp(from.height, to.height, e))
        let centre = CGPoint(x: WelcomeMotion.lerp(from.midX, to.midX, e),
                             y: WelcomeMotion.lerp(from.midY, to.midY, e) - lift * sin(.pi * e))
        return CGRect(x: centre.x - size.width / 2, y: centre.y - size.height / 2, width: size.width, height: size.height)
    }
}

/// Startup is a state machine so an old identity, missing pixels or a resize cannot consume the wait.
struct FilmLabExportViewerReadiness {
    enum Step { case waiting, needsPresentation, ready }
    private var rect: CGRect?
    private var stamp: String?
    private var presentedAt: Double?

    mutating func observe(matching: Bool, pixelsReady: Bool, rect: CGRect?, stamp: String?, at time: Double) -> Step {
        guard matching, pixelsReady, let rect, rect.width > 1, rect.height > 1, let stamp else {
            self = Self(); return .waiting
        }
        if self.rect != rect || self.stamp != stamp {
            self.rect = rect; self.stamp = stamp; presentedAt = nil
        }
        guard let presentedAt else { return .needsPresentation }
        return time - presentedAt >= 0.8 ? .ready : .waiting
    }
    mutating func presented(at time: Double) { presentedAt = time }
}

@MainActor
struct FilmLabExportViewerProbe: UIViewRepresentable {
    let frameID: LibraryFrame.ID
    let aspect: CGFloat
    func makeUIView(context: Context) -> FilmLabExportViewerSurface { FilmLabExportViewerSurface() }
    func updateUIView(_ view: FilmLabExportViewerSurface, context: Context) {
        view.frameID = frameID; view.aspect = aspect
        FilmLabExportStage.shared.viewerSurface = view
    }
}

@MainActor
final class FilmLabExportViewerSurface: UIView {
    var frameID: LibraryFrame.ID?
    var aspect: CGFloat = 1
    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false; accessibilityElementsHidden = true; backgroundColor = .clear
    }
    required init?(coder: NSCoder) { nil }
    var pictureInWindow: CGRect? {
        guard let window, bounds.width > 1, bounds.height > 1 else { return nil }
        return convert(FilmLabExportGeometry.fit(in: bounds, aspect: aspect), to: window)
    }
}

@MainActor
struct FilmLabExportCurtainCoordinates: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView(); view.isUserInteractionEnabled = false; view.accessibilityElementsHidden = true
        FilmLabExportStage.shared.curtainSurface = view
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { FilmLabExportStage.shared.curtainSurface = view }
}

/// A presentation opportunity, not a claim that we read back a GPU drawable. The demo also requires
/// the canvas identity, cached pixels and unchanged measured picture bounds for another 0.8 seconds.
@MainActor
final class FilmLabExportDisplayFence: NSObject {
    private var continuation: CheckedContinuation<Bool, Never>?
    private var link: CADisplayLink?
    private var timeout: Task<Void, Never>?
    private var keepAlive: FilmLabExportDisplayFence?
    private var ticks = 0

    static func wait() async -> Bool {
        await withCheckedContinuation { continuation in
            let fence = FilmLabExportDisplayFence()
            fence.continuation = continuation; fence.keepAlive = fence
            let link = CADisplayLink(target: fence, selector: #selector(tick(_:)))
            fence.link = link; link.add(to: .main, forMode: .common)
            fence.timeout = Task { @MainActor [weak fence] in
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                fence?.finish(false)
            }
        }
    }
    @objc private func tick(_ link: CADisplayLink) {
        ticks += 1
        if ticks >= 2 { finish(true) }
    }
    private func finish(_ presented: Bool) {
        link?.invalidate(); link = nil; timeout?.cancel(); timeout = nil
        continuation?.resume(returning: presented); continuation = nil; keepAlive = nil
    }
}
