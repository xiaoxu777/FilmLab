// A single display-sized raster travels from the stack into the pocket.
import CoreImage
import SwiftUI
import UIKit

struct FilmLabExportPrint: Identifiable, Sendable {
    let id: Int
    let image: CGImage
    var aspect: CGFloat { CGFloat(image.width) / CGFloat(image.height) }
    static let border: CGFloat = 0.030

    static func fit(_ aspect: CGFloat, in box: CGSize) -> CGSize {
        let w = min(box.width, box.height * aspect)
        return CGSize(width: w, height: w / aspect)
    }
}

/// Only the immutable selection of the edited picture comes from the main actor. Decode, film
/// layout, crop, photometry and the final bitmap share this serial worker across replacements.
actor FilmLabExportRaster {
    static let shared = FilmLabExportRaster()
    private static let targetMean = 0.16
    private static let pictureTransmissionSRGB = 0.78
    private let linear = CGColorSpace(name: CGColorSpace.linearSRGB)!
    private let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    private lazy var context = CIContext(options: [.workingColorSpace: linear, .cacheIntermediates: false, .useSoftwareRenderer: true])

    func load(id: Int, source: FilmLabExportShow.Source, box: CGSize, scale: CGFloat) async -> FilmLabExportPrint? {
        let frame = source.frame, edit = source.edit
        let edge = max(box.width, box.height) * scale
        let crop = edit.printCrop.crop
        let framing = (edit.filmEdge.effective ? edit.filmEdge.framing : nil) ?? edit.geometry
        let printFraction = frame.isPair ? 1 : min(crop.width, crop.height)
        let gateFraction = frame.shownDevelop == nil ? min(framing.crop.width, framing.crop.height) : 1
        func longEdge(_ fraction: Double) -> Int {
            max(64, Int(ceil(edge / max(0.25, fraction) / 64)) * 64)
        }
        let pixels = longEdge(printFraction * gateFraction)
        guard !Task.isCancelled, let thumb = await ThumbnailStore.shared.image(source.picture, maxPixel: pixels),
              !Task.isCancelled, let bitmap = thumb.cgImage else { return nil }
        return autoreleasepool {
            // An in-memory develop may be returned at its native size. Bound it before any crop
            // or perspective work. File thumbnails already carry ImageIO's orientation transform.
            var face = thumb.imageOrientation == .up ? CIImage(cgImage: bitmap) : (CIImage(image: thumb) ?? CIImage(cgImage: bitmap))
            let k = min(1, CGFloat(pixels) / max(face.extent.width, face.extent.height))
            face = face.transformed(by: .init(scaleX: k, y: k))
            if frame.shownDevelop == nil {
                let film = FilmEdgeResolver.resolve(frame: frame, edit: edit, bodySeed: source.bodySeed, source: source.geometry)
                guard !Task.isCancelled else { return nil }
                let cut = film?.framing ?? edit.geometry
                if !cut.isIdentity { face = HostCut.image(face, by: cut) }
                if let film {
                    guard let canvas = filmFace(face, film: film, edit: edit, pixels: longEdge(printFraction)) else { return nil }
                    face = canvas
                } else if !frame.isPair, let date = FilmEdgeResolver.dateAlone(frame: frame, edit: edit, source: source.geometry) {
                    let path = FilmGeometry.outline(date.marks).cgPath
                    let size = CGSize(width: Double(date.size.width) * date.px, height: Double(date.size.height) * date.px)
                    if let stamp = drawing(size: size, pixels: Int(max(face.extent.width, face.extent.height)), paint: { ctx in
                        ctx.setFillColor(red: 1, green: 0.40, blue: 0.14, alpha: 1); ctx.addPath(path); ctx.fillPath()
                    }) {
                        let overlay = stamp.transformed(by: .init(scaleX: face.extent.width / stamp.extent.width,
                                                                   y: face.extent.height / stamp.extent.height))
                        face = overlay.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: face])
                    }
                }
            }
            if !frame.isPair && !edit.printCrop.isIdentity { face = HostCut.image(face, by: edit.printCrop.onFinished(face.extent.size)) }
            guard !Task.isCancelled, face.extent.width > 0, face.extent.height > 0 else { return nil }
            let border = FilmLabExportPrint.border
            let ratio = face.extent.width / face.extent.height
            let outer = FilmLabExportPrint.fit(1 / ((1 - 2 * border) / ratio + 2 * border), in: box)
            let w = max(1, (outer.width * scale).rounded()), h = max(1, (outer.height * scale).rounded())
            let inset = min((w * border).rounded(), (min(w, h) - 1) / 2)
            let area = CGRect(x: 0, y: 0, width: w, height: h)
            let inner = area.insetBy(dx: inset, dy: inset)
            face = face.transformed(by: .init(translationX: -face.extent.minX, y: -face.extent.minY))
                .transformed(by: .init(scaleX: inner.width / face.extent.width, y: inner.height / face.extent.height))

            // Clip the edited thumb to the selected proof gamut at stage size, before metering.
            if source.gamut.proofs {
                let space = source.gamut == .adobeRGB ? CGColorSpace(name: CGColorSpace.adobeRGB1998)! : srgb
                guard let proof = context.createCGImage(face, from: CGRect(origin: .zero, size: inner.size), format: .RGBA8, colorSpace: space) else { return nil }
                face = CIImage(cgImage: proof)
            }
            face = face.transformed(by: .init(translationX: inset, y: inset)).cropped(to: inner)
            let rgb = FilmLabExportMaterials.stockRGB
            let stock = CIColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1, colorSpace: srgb)!
            let paper = CIImage(color: stock).cropped(to: area)
            let gain = measuredGain(face.composited(over: paper), area: area)
            // Meter before adding room attenuation; otherwise the meter would cancel it.
            let light = CGFloat(pow((Self.pictureTransmissionSRGB + 0.055) / 1.055, 2.4))
            let dimFace = multiply(face, light, light * 0.995, light * 0.985)
            let print = multiply(dimFace.composited(over: paper), gain, gain, gain)
            guard !Task.isCancelled, let image = context.createCGImage(print, from: area, format: .RGBA8, colorSpace: srgb) else { return nil }
            return FilmLabExportPrint(id: id, image: image)
        }
    }

    private func multiply(_ image: CIImage, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CIImage {
        image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: r, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: g, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: b, w: 0)])
    }

    private func measuredGain(_ image: CIImage, area: CGRect) -> CGFloat {
        let mean = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: area)])
        var rgba = [Float](repeating: 0, count: 4)
        rgba.withUnsafeMutableBytes {
            context.render(mean, toBitmap: $0.baseAddress!, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBAf, colorSpace: linear)
        }
        let y = 0.2126 * Double(rgba[0]) + 0.7152 * Double(rgba[1]) + 0.0722 * Double(rgba[2])
        return CGFloat(min(1, max(0.5, Self.targetMean / max(y, 0.0001))))
    }

    /// FilmCanvasView's developed face for a camera preview. Kept develops already include all
    /// of this. The resolved gate, neighbour advances, carrier, ink and date come from the app.
    private func filmFace(_ face: CIImage, film: ResolvedFilmEdge, edit: FrameEdit, pixels: Int) -> CIImage? {
        let g = film.geometry, canvas = g.canvasMM, tr = g.filmToCanvas
        guard let photo = context.createCGImage(face, from: face.extent) else { return nil }
        return drawing(size: canvas, pixels: pixels) { ctx in
            let rect = CGRect(origin: .zero, size: canvas)
            func path(_ p: Path) { ctx.addPath(p.applying(tr).cgPath) }
            let carrier = g.request.mode == .strip ? g.request.scan.look.carrier : "none"
            if carrier != "none" {
                ctx.setFillColor(gray: carrier == "open" ? 1 : 0, alpha: 1); ctx.fill(rect)
                let reach = max(g.sHi - g.sLo, g.filmW) * 2
                path(Path(CGRect(x: g.sLo - reach, y: 0, width: g.sHi - g.sLo + 2 * reach, height: g.filmW)))
                ctx.clip()
            }
            ctx.setFillColor(red: 14/255, green: 11/255, blue: 9/255, alpha: 1); ctx.fill(rect)
            func gate(_ opening: Path, advance: Double) {
                ctx.saveGState(); defer { ctx.restoreGState() }
                path(opening); ctx.clip()
                let place = g.pictureBox
                ctx.translateBy(x: tr.a * advance + place.centre.x, y: tr.b * advance + place.centre.y)
                ctx.rotate(by: place.tilt * .pi / 180)
                ctx.translateBy(x: -place.centre.x + place.box.minX, y: -place.centre.y + place.box.maxY)
                ctx.scaleBy(x: 1, y: -1); ctx.draw(photo, in: CGRect(origin: .zero, size: place.box.size))
            }
            gate(g.gateOpening, advance: 0)
            for (opening, advance) in zip(g.neighbourOpenings, [-g.neighbourPrev, g.neighbourNext]) { gate(opening, advance: advance) }
            if g.request.holes == .white { ctx.setFillColor(red: 246/255, green: 244/255, blue: 240/255, alpha: 1) }
            else { ctx.setFillColor(gray: 0, alpha: 1) }
            path(g.holesPath); ctx.fillPath()
            if let ink = EdgeLook.of(edit.params.filmStock).ink(on: edit.filmEdge.format).cgColor {
                ctx.setFillColor(ink); path(g.edgeOutline); ctx.fillPath()
            }
            if !g.date.isEmpty {
                ctx.setBlendMode(.plusLighter); ctx.setFillColor(red: 1, green: 0.40, blue: 0.14, alpha: 1)
                path(g.dateOutline); ctx.fillPath()
            }
        }
    }

    private func drawing(size: CGSize, pixels: Int, paint: (CGContext) -> Void) -> CIImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let k = CGFloat(pixels) / max(size.width, size.height)
        let w = max(1, Int((size.width * k).rounded())), h = max(1, Int((size.height * k).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: CGFloat(w) / size.width, y: -CGFloat(h) / size.height)
        ctx.interpolationQuality = .high
        paint(ctx)
        return ctx.makeImage().map { CIImage(cgImage: $0) }
    }
}
