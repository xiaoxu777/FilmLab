//  FilmLabExportPreviewMotion.swift — one cached photograph, from the canvas into the post and back.
//
//  Geometry is captured at the endpoints. During the move only the picture's uniform scale/offset, the window's
//  scale/offset and opacity change. In particular the picture is never stretched to match a platform's crop.

import SwiftUI
import UIKit

enum FilmLabExportPreviewMotion {
    static let slow: Double = {
        let arguments = CommandLine.arguments
        let legacy = arguments.contains("--filmlab-motion-slow")
        guard let index = arguments.firstIndex(of: "--filmlab-preview-slow"), index + 1 < arguments.count,
              let factor = Double(arguments[index + 1]), factor.isFinite, factor > 0 else { return legacy ? 4 : 1 }
        return legacy ? max(4, factor) : factor
    }()
    static let calmCheck = CommandLine.arguments.contains("--filmlab-reduce-motion")
    static let duration: Double = 0.35 * slow
    static let fade: Double = 0.2 * slow
    // The complete phone leaves promptly; only the photograph uses the longer return curve.
    static let phoneExitDuration: Double = 0.14 * slow
    static var phoneExit: Animation { .easeOut(duration: phoneExitDuration) }
    // Reading time at the whole-phone pose, measured after motion has settled, in wall seconds.
    static let wholePhoneHold: Double = 6
    // From preview arrival, then at the same wall-time interval. Pair with --filmlab-export-preview-near off
    // to capture the first manual approach even when the interval exceeds the automatic hold.
    @MainActor static let deviceClickInterval: Double? = {
        guard FilmLabCheckCopy.isOne,
              let seconds = FilmLabCheckArgs.value("--filmlab-export-device-click").flatMap(Double.init),
              seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }()
    // Check-only launch stabilisation is wall time, independent of animation slow motion.
    static let launchGraceDuration: Double = 2
    static let coachDelay: Double = 0.4 * slow
    static let coachBobDuration: Double = 1.2 * slow
    static var move: Animation { .easeOut(duration: duration) }
    // Pull back on a bounded curve before replacing the feed.
    static let zoomOutDuration: Double = 0.45 * slow
    // A nearly critically damped approach; no perceptible overshoot at the post.
    static let zoomInResponse: Double = 0.95 * slow
    static var zoomOut: Animation { .easeInOut(duration: zoomOutDuration) }
    static var near: Animation { .spring(response: zoomInResponse, dampingFraction: 1) }
    static let photoDuration: Double = 0.4 * slow
    static var photo: Animation { .spring(response: photoDuration, dampingFraction: 0.92) }
    static let feedSettleDuration: Double = 0.4 * slow
    // A bounded, soft landing: a spring's settling tail must not hold the canvas handoff past 0.6 s.
    static let returnDuration: Double = 0.5 * slow
    static var returning: Animation { .timingCurve(0.2, 0.85, 0.25, 1, duration: returnDuration) }
    static var crossfade: Animation { .easeInOut(duration: fade) }

    // DevelopCanvas.fitSize(in:), including its Mac-point inset and rounding. This overlay is in that canvas's
    // own scene points, before the shell's interface scale. Export opens at fit; no viewport is created here.
    static func viewerRect(in whole: CGSize, aspect: CGFloat, rounded: Bool) -> CGRect {
        let inset = (12 * 10 / 9 / InterfaceScale.padTarget).rounded()
        let area = CGSize(width: max(whole.width - inset * 2, 1), height: max(whole.height - inset * 2, 1))
        let a = max(aspect, 0.0001)
        let width = min(area.width, area.height * a)
        let size = rounded
            ? (area.width / max(area.height, 1) > a
                ? CGSize(width: width.rounded(), height: area.height)
                : CGSize(width: width, height: (width / a).rounded()))
            : CGSize(width: width, height: width / a)
        return CGRect(x: (whole.width - size.width) / 2, y: (whole.height - size.height) / 2,
                      width: size.width, height: size.height)
    }
}

/// Border is geometry, never the identity of a screen. Replacing that screen fades both opaque feeds through
/// the black hardware and destroys the picture's retained decode, which made every border change flash.
struct FilmLabExportPreviewChoice: Equatable {
    var kind: FilmLabExportPurpose.Kind
    var second: Bool
    var dark: Bool
    var border: FilmLabExportBorder
    var id: String { "\(kind.rawValue)-\(second)-\(dark)-\(border.rawValue)" }
    var screenID: String { "\(kind.rawValue)-\(second)" }
    var purpose: FilmLabExportPurpose { FilmLabExportPurpose(kind: kind) }
}

struct FilmLabExportPreviewPhotoAnchor {
    let bounds: Anchor<CGRect>
    let frameID: LibraryFrame.ID
    let radius: CGFloat
    let bottomRadius: CGFloat
}

struct FilmLabExportPreviewPhotoKey: PreferenceKey {
    static var defaultValue: FilmLabExportPreviewPhotoAnchor? { nil }
    static func reduce(value: inout FilmLabExportPreviewPhotoAnchor?, nextValue: () -> FilmLabExportPreviewPhotoAnchor?) {
        value = nextValue() ?? value
    }
}

struct FilmLabExportPreviewFocusKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

struct FilmLabExportPreviewFocus: Equatable {
    let choice: String
    let rect: CGRect
}

/// Both poses are derived from today's geometry. No screen-space rectangle survives a resize in the near view.
struct FilmLabExportPreviewPose {
    let whole: CGRect
    let near: CGRect

    init(whole: CGRect, focus: CGRect?, viewport: CGRect, fittingSize: CGSize) {
        self.whole = whole
        guard let focus, focus.width > 0, focus.height > 0 else { near = whole; return }
        let scale = 0.9 * min(fittingSize.width / focus.width, fittingSize.height / focus.height)
        near = CGRect(x: viewport.midX - (FilmLabPhoneMetrics.bezel + focus.midX) * scale,
                      y: viewport.midY - (FilmLabPhoneMetrics.bezel + focus.midY) * scale,
                      width: FilmLabPhoneMetrics.width * scale, height: FilmLabPhoneMetrics.height * scale)
    }

    func rect(at zoom: CGFloat) -> CGRect {
        CGRect(x: whole.minX + (near.minX - whole.minX) * zoom,
               y: whole.minY + (near.minY - whole.minY) * zoom,
               width: whole.width + (near.width - whole.width) * zoom,
               height: whole.height + (near.height - whole.height) * zoom)
    }

    func transform(_ rect: CGRect, at zoom: CGFloat) -> CGRect {
        let phone = self.rect(at: zoom)
        let scale = phone.width / max(whole.width, 0.0001)
        return CGRect(x: phone.minX + (rect.minX - whole.minX) * scale,
                      y: phone.minY + (rect.minY - whole.minY) * scale,
                      width: rect.width * scale, height: rect.height * scale)
    }
}

/// Resolved inside the unscaled feed. Neither the phone's animated offset nor its scale can feed back into this.
struct FilmLabExportPreviewSlot: Equatable {
    let choice: String
    let frameID: LibraryFrame.ID
    let rect: CGRect
    let radius: CGFloat
    let bottomRadius: CGFloat
}

/// An existing decoded image only. Unlike FramePicture/Layer2Picture this view has no task, decode or display-size
/// request. The same frozen pixels are used in the post during the move, so handing off cannot change rendition.
struct FilmLabExportPreviewPixels: View {
    let image: UIImage
    let crop: Geometry?
    let baseSize: CGSize

    var body: some View {
        if let crop {
            GeometryPicture(geometry: crop, imageSize: baseSize) { _ in picture }
        } else {
            picture
        }
    }

    private var picture: some View { Image(uiImage: DisplayPicture.drawn(image)).resizable().aspectRatio(contentMode: .fit) }
}

struct FilmLabExportPreviewFlight {
    let pixels: FilmLabExportPreviewPixels
    let area: CGSize
    let start: CGRect
    let end: CGRect
    let startPicture: CGSize
    let endPicture: CGSize
    let endFrame: CGSize
    let endPixelBleed: CGFloat
    let sheetColour: Color
    let frameColour: Color?
    let radius: CGFloat
    let bottomRadius: CGFloat

    init(pixels: FilmLabExportPreviewPixels, area: CGSize, start: CGRect, end: CGRect,
         shot: FilmLabPurposeShot, radius: CGFloat, bottomRadius: CGFloat, screenScale: CGFloat) {
        self.pixels = pixels; self.area = area; self.start = start; self.end = end
        let rendition = shot.renditionSizes(end.width, end.height, border: shot.border)
        startPicture = shot.innerPicture(in: start.size)
        endPicture = rendition.picture
        endFrame = rendition.framed
        frameColour = shot.hasFrameBorder ? shot.frameColour : nil
        // Match the slot's two logical points of bleed at the endpoint; keep the canvas endpoint exact.
        endPixelBleed = shot.hasFrameBorder ? 0 : 2 * screenScale / max(min(endPicture.width, endPicture.height), 1)
        sheetColour = shot.border == .none ? Color(white: 0.08) : shot.sheetColour
        self.radius = radius; self.bottomRadius = bottomRadius
    }
}

/// A fixed-size plane and a separately transformed crop window. Crop/sheet changes therefore preserve the photo's
/// aspect, including when a square tile is the endpoint. The square part of the mask fades away to the post's corners.
struct FilmLabExportPreviewMovingPhoto: View, Animatable {
    let flight: FilmLabExportPreviewFlight?
    let pose: FilmLabExportPreviewPose
    var progress: CGFloat
    var zoom: CGFloat

    nonisolated var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(progress, zoom) }
        set { progress = newValue.first; zoom = newValue.second }
    }

    var body: some View {
        if let f = flight {
            // Departure holds the phone's last pose while this plane alone returns. At progress one the copy
            // covers the near post; at zero its position, scale and mask exactly match the canvas.
            let end = pose.transform(f.end, at: zoom)
            let magnification = end.width / max(f.end.width, 0.0001)
            let x = f.start.midX + (end.midX - f.start.midX) * progress - f.area.width / 2
            let y = f.start.midY + (end.midY - f.start.midY) * progress - f.area.height / 2
            let sx = f.start.width / max(end.width, 1)
            let sy = f.start.height / max(end.height, 1)
            let pictureWidth = f.startPicture.width + (f.endPicture.width * magnification - f.startPicture.width) * progress
            let pictureHeight = f.startPicture.height + (f.endPicture.height * magnification - f.startPicture.height) * progress
            ZStack {
                f.sheetColour
                if let colour = f.frameColour {
                    colour.frame(width: f.start.width + (f.endFrame.width * magnification - f.start.width) * progress,
                                 height: f.start.height + (f.endFrame.height * magnification - f.start.height) * progress)
                        .offset(x: x, y: y)
                }
                f.pixels
                    .frame(width: pictureWidth, height: pictureHeight)
                    // The resting slot's bleed arrives continuously, with no scale twitch at the handoff.
                    .scaleEffect(1 + f.endPixelBleed * progress)
                    .offset(x: x, y: y)
            }
            .frame(width: f.area.width, height: f.area.height)
            .mask {
                ZStack {
                    UnevenRoundedRectangle(topLeadingRadius: f.radius * magnification, bottomLeadingRadius: f.bottomRadius * magnification,
                                           bottomTrailingRadius: f.bottomRadius * magnification, topTrailingRadius: f.radius * magnification,
                                           style: .continuous)
                    Rectangle().opacity(1 - progress)
                }
                .frame(width: end.width, height: end.height)
                .scaleEffect(x: sx + (1 - sx) * progress, y: sy + (1 - sy) * progress)
                .offset(x: x, y: y)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
