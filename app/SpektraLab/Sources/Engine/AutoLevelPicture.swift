//  AutoLevelPicture.swift — Auto Level's two witnesses read off a picture: its lines and Vision's horizon.
//
//  The arithmetic is `AutoLevel` (Model, no Vision); this is the part that needs the system: the horizon
//  (`VNDetectHorizonRequest`, on the device, no model of ours, nothing downloaded) and the picture drawn grey. Called
//  off the main thread by the crop page (`CropPage.autoLevel`), on the picture it already draws.

import CoreGraphics
import Foundation
import Vision

enum AutoLevelPicture {
    /// The straighten for `image`, the whole frame the crop page shows (the source, or the finished picture), on a
    /// frame `imageSize` large under `geometry` (its perspective and turns; its angle is not read). Nil: nothing to
    /// level by.
    static func answer(_ image: CGImage, imageSize: CGSize, geometry: Geometry) -> AutoLevel.Answer? {
        guard let luma = AutoLevel.Luma(image) else { return nil }
        let analysed = CGSize(width: luma.width, height: luma.height)
        let found = AutoLevel.segments(in: luma)
        let level = horizon(image).flatMap { line -> Double? in
            // Vision's line, normalised with its origin at the bottom left, as a segment of the analysed picture.
            let s = AutoLevel.Segment(a: CGPoint(x: line.a.x * analysed.width, y: (1 - line.a.y) * analysed.height),
                                      b: CGPoint(x: line.b.x * analysed.width, y: (1 - line.b.y) * analysed.height))
            return AutoLevel.straighten(s, analysed: analysed, imageSize: imageSize, geometry: geometry)
        }
        return AutoLevel.answer(segments: found, analysed: analysed, imageSize: imageSize, geometry: geometry, horizon: level)
    }

    /// Vision's horizon as two points of a line across the picture, normalised, origin bottom left (Vision's own
    /// space), or nil where it sees none or is unsure of it.
    ///
    /// `VNHorizonObservation.transform` is the transform that would level the picture (`angle` is its rotation): the
    /// horizon is taken as the picture's own level line carried back by its inverse, so it stands in pixels whatever
    /// the picture's shape, and its sign is the transform's rather than a reading of `angle`'s documentation.
    static func horizon(_ image: CGImage) -> (a: CGPoint, b: CGPoint)? {
        let request = VNDetectHorizonRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil,
              let seen = request.results?.first, seen.confidence >= 0.3 else { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        // The transform is in the picture's pixels, y up, about its origin: a level line through the middle, taken back.
        let back = seen.transform.inverted()
        let a = CGPoint(x: w * 0.2, y: h / 2).applying(back), b = CGPoint(x: w * 0.8, y: h / 2).applying(back)
        guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else { return nil }
        return (CGPoint(x: a.x / w, y: a.y / h), CGPoint(x: b.x / w, y: b.y / h))
    }
}
