//  FollowedCrops.swift — Edit's crops the film edge moved, a frame's last each (the owner, 2026-12-27: 「跟着照片走」).
//
//  The rule is `HeldEdgePlace.follow`, what is remembered of a frame `FollowedCrop`; asked for by
//  `AppServices.cropFollowing` wherever an edit lands. For the run only: the crop itself is what is stored.

import Foundation

@MainActor
final class FollowedCrops {
    static let shared = FollowedCrops()
    private var kept: [UUID: FollowedCrop] = [:]

    /// Whether a change can have made another finished picture of the photograph: anything of the film but where the
    /// photograph is under its gate. Two values compared, asked at every step of every control; the layouts say the rest.
    static func edgeMoved(from a: FrameEdit, to b: FrameEdit) -> Bool {
        var edge = a.filmEdge
        edge.framing = b.filmEdge.framing
        return edge != b.filmEdge || a.appliesFilm != b.appliesFilm || a.frameSeed != b.frameSeed
    }

    func follow(_ crop: Geometry, of frame: LibraryFrame, from a: FinishedLayout, to b: FinishedLayout) -> Geometry {
        let made = FollowedCrop(crop, from: a, to: b, develop: frame.developed?.stamp, last: kept[frame.id])
        if kept.count > 20_000 { kept.removeAll() }
        kept[frame.id] = made
        return made.crop
    }

    func laid(_ crop: Geometry, of id: UUID, from a: FinishedLayout, on b: FinishedLayout) -> Geometry? { kept[id]?.laid(crop, from: a, on: b) }

    /// Edit's crop on the develop the library has of a frame: as it is stored, and until the develop with the new edge is
    /// there, where it lay on the old one.
    func onDevelop(_ frame: LibraryFrame) -> Geometry {
        guard let k = kept[frame.id], k.crop == frame.edit.printCrop, let stamp = k.develop, stamp == frame.developed?.stamp else { return frame.edit.printCrop }
        return k.onDevelop
    }
}
