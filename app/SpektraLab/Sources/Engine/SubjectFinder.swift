//  SubjectFinder.swift — 主体, 背景 and 人: the subject and the people of a photograph, found on this Mac (PRD-E §5.3,
//  RFC-052 §5, §8.3, §9; M1c).
//
//  **What is asked** (RFC-052 §9), each of Apple's Vision on this Mac, no model file, nothing downloaded or uploaded:
//
//  | mask | request | what comes back here (measured, `tools/subject_find.sh`) |
//  |---|---|---|
//  | 主体 (背景 by the part's invert) | `GenerateForegroundInstanceMaskRequest`, all instances, `generateScaledMask(for:scaledToImageFrom:)` | a float mask at the rendition's size, from a 512 × 512 model mask |
//  | 人 n | whole-frame instances + human/face rectangle crops (instance first, segmentation fallback) | up to eight deduplicated people, left to right, in S |
//  | 全部人物 | `VNGeneratePersonSegmentationRequest` `.accurate`, union every selectable row | rendition size; never excludes a person who has a row |
//  | 天空 | `VNGenerateSkySegmentationRequest`, quality 0 (not in the SDK's headers: `VisionDetector.sky`), then `Sky.cleaned` | rendition size, half-float, edges already refined by Vision |
//
//  Each mask request's revision is **pinned** (`.revision1`, the only one this system lists, and recorded in the asset's
//  provenance), never "the latest": a later system's revision 2 is a new detector, asked for by name in a later
//  build, never taken silently. Human/face proposals record their actual revision in `detector`. All three Swift requests are declared for Mac Catalyst 18 in this SDK (Xcode 27.2's
//  `arm64e-apple-ios-macabi.swiftinterface`: `@available(… iOS 18.0 …)`), the app's floor; the segmentation is asked
//  through its `VN…` form all the same, for its pixels (`VisionDetector.people`).
//
//  **What it is found on**: a display-referred rendition of the *source* in S (RFC-052 §5) — the uncut decode after
//  EXIF orientation and, where the edit has it on, the decoder's lens correction: for a RAW the page's kept decode
//  (`RawProxy`) where it is large enough, else the RAW decoded by the app's own recipe (`RawExposure.prepare`, the
//  edit's decode settings); for any other file ImageIO's picture with its orientation applied. Never the developed
//  picture (the film, the paper and black and white must not change what a subject is), never a cut. Rendered once to
//  8-bit sRGB (the linear decode with sRGB's curve, clipped) at `renditionLongEdge`: see its note for the measurement.
//
//  **What it returns**: an 8-bit picture in S at the size the detector returned, capped at L_c (4096), and its
//  provenance (`FoundMask`: kind, instance, detector, revision, system build, the rendition's fingerprint, the decode
//  geometry). A result is tagged with the frame and the decode geometry it was made from (`FindTag`); a result that
//  lands after the page moved to another frame, or after the decode's geometry changed, is dropped (`focus`,
//  `Failure.dropped`). The page keeps one memo, the focused frame's (`people` a second time answers at once).
//
//  **When a request is not there** (an Intel Mac whose GPU the model does not run on, RFC-052 §9's gate 11, unverified
//  here): `Failure.unavailable`, which the interface says as "not available on this Mac"; the brush and the gradients
//  need no detector. `UnavailableDetector` forces that path for a check.
//
//  An actor of its own, off the main actor. Crop recovery adds bounded requests (12 targets, 8 rows);
//  `tools/mask5_probe.sh` measures warm old/new runs including the decode, separately from the first model load.

import CoreGraphics
import CoreImage
import Accelerate
import CoreVideo
import CryptoKit
import Foundation
import ImageIO
import Vision

/// What a find is made from: the frame, its original and the decode the edit asks of it.
struct FindSource: Sendable, Equatable {
    var frame: UUID
    var url: URL
    var isRAW: Bool
    var decode: DecodeSettings
    /// A RAW's kept uncut decode (`RawProxy`), read where it is at least the rendition's size.
    var proxy: URL? = nil

    /// The decode's geometry as a word: what moves the picture in S. Today a RAW's lens correction, and whose it is
    /// with which distortion where the app corrects it (`LensCorrection.geometryWord`: "" otherwise, so other frames'
    /// words are what they were; the light falloff moves no pixel's place); orientation is the file's own and always
    /// applied.
    var geometry: String { isRAW ? "raw|lens=\(decode.lensCorrection ? 1 : 0)" + lensWord : "image" }
    var lensWord: String { LensCorrection.geometryWord(source: url, decode: decode, isRAW: isRAW) }
    var tag: FindTag { FindTag(frame: frame, geometry: geometry) }
    /// The layer's `madeOn` for a mask found on this source (RFC-052 §8.1).
    var madeOn: MaskMadeOn { MaskMadeOn(lensCorrection: isRAW && decode.lensCorrection, lensWord: lensWord) }
}

/// Which frame and which decode a result is of.
struct FindTag: Hashable, Sendable {
    var frame: UUID
    var geometry: String
}

/// A rectangle in S, normalised (origin top-left).
struct MaskRect: Equatable, Sendable, Codable {
    var x: Double, y: Double, width: Double, height: Double
}

/// One found mask, not yet kept: its picture and provenance, and the box of its covered part.
struct FoundResult: Sendable {
    var tag: FindTag
    /// The provenance (`invert` false: 背景 is the part's).
    var mask: FoundMask
    var picture: FoundPicture
    /// The box of what is covered (≥ ½), in S; nil where nothing is.
    var box: MaskRect?
}

/// 人's menu (MASKS-SPEC §6.4): 全部人物 and each person, with the square the menu shows of them.
struct PeopleResult: Sendable {
    struct Person: Sendable {
        /// 1-based, the menu's 人物 n.
        var number: Int
        var found: FoundResult
        /// A square of the photograph (in its pixels) round the person, in S: the menu's 28 × 28.
        var thumbnail: MaskRect
    }
    var tag: FindTag
    /// Whole-frame segmentation union every selectable row; nil where nobody is found.
    var all: FoundResult?
    var people: [Person]
    /// The count 全部人物 shows: the deduplicated people, numbered left to right.
    var count: Int { people.count }
}

/// What finds the masks: Vision, or a check's stand-in.
protocol MaskDetector: Sendable {
    /// Every instance of the foreground as one mask; nil where nothing is found.
    func subject(_ image: CGImage) async throws -> FoundPicture?
    /// One mask a person.
    func persons(_ image: CGImage) async throws -> [FoundPicture]
    /// All people as one matte, at the model's size; nil where nobody is.
    func people(_ image: CGImage) async throws -> FoundPicture?
    /// Independent proposals for people the whole-frame model's four slots missed. Stand-ins need none.
    func personRegions(_ image: CGImage) async throws -> [PersonRegion]
    /// The sky as the detector sees it, at the image's size, before `SubjectFinder.Sky.cleaned`; nil where it answers
    /// nothing.
    func sky(_ image: CGImage) async throws -> FoundPicture?
}
extension MaskDetector {
    func personRegions(_ image: CGImage) async throws -> [PersonRegion] { [] }
    /// A stand-in with no sky of its own: the request is not there, as on a system without it.
    func sky(_ image: CGImage) async throws -> FoundPicture? { throw SubjectFinder.Failure.unavailable("no sky request") }
}

/// All rectangles are in S (top-left). The anchor is the expected head/upper chest, not a second mask.
struct PersonRegion: Sendable {
    var bounds: CGRect
    var confidence: Double
    var detector: String
    var kind = Kind.full
    enum Kind: Sendable { case full, upper, face }
    var body: CGRect {
        switch kind {
        case .full: bounds
        case .upper: CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bounds.height * 1.9)
        case .face: CGRect(x: bounds.minX - bounds.width, y: bounds.minY - bounds.height * 0.15,
                           width: bounds.width * 3, height: bounds.height * 6)
        }
    }
    var anchor: CGRect {
        if kind == .face { return bounds }
        return CGRect(x: bounds.minX + bounds.width * 0.25, y: bounds.minY,
                      width: bounds.width * 0.5, height: bounds.height * (kind == .full ? 0.28 : 0.5))
    }
}

actor SubjectFinder {
    enum Failure: Error, Equatable, CustomStringConvertible {
        /// The request does not run on this Mac (its model, its GPU): the button says "not available on this Mac".
        case unavailable(String)
        /// The source could not be read or decoded.
        case noSource(String)
        /// The request ran and failed.
        case failed(String)
        /// The page moved to another frame, or the decode's geometry changed, while it was looked for.
        case dropped
        var description: String {
            switch self {
            case .unavailable(let s): "not available on this Mac: \(s)"
            case .noSource(let s): "the photograph could not be read for finding: \(s)"
            case .failed(let s): "finding failed: \(s)"
            case .dropped: "a result for a frame or decode that is no longer open: dropped"
            }
        }
    }

    /// The detectors' names and pinned revisions, as the provenance records them.
    static let subjectDetector = "GenerateForegroundInstanceMaskRequest"
    static let personDetector = "GeneratePersonInstanceMaskRequest"
    static let peopleDetector = "GeneratePersonSegmentationRequest.accurate"
    static let skyDetector = "VNGenerateSkySegmentationRequest.quality0+Sky.cleaned.1"
    static let revision = 1
    /// L_c (RFC-052 §4.4): a found picture is never larger.
    static let maxLongEdge = 4096
    /// **The rendition's long edge: 2048.** The two instance requests answer at the rendition's size, upscaled from a
    /// 512 × 512 model mask, so this is the found picture's size too. Measured (`tools/subject_find.sh --sizes`, this
    /// Mac, an M3 Max, 2026-11-13; five photographs, 24–60 MP RAWs and a JPEG; a process an edge): against 4096's mask,
    /// 2048's mean difference is 0.0002–0.0013 of full scale for 主体 (IoU at ½ 0.996–0.999) and 0.0007–0.0019 for a
    /// person (IoU 0.98–0.995, where the two runs number the same person alike); 1024's is 2–4 times that (a person's
    /// IoU 0.83–0.97). The cost hardly moves with it: the request 0.03–0.06 s warm (主体) and 0.13–0.53 s (人) from 1024
    /// to 4096, and the peak footprint is the RAW's decode (0.5–1.2 GB at any edge), not the mask's. 2048 is where the
    /// difference stops falling; 4096 would double the file and the bake's read for nothing the model saw.
    static let renditionLongEdge = 2048

    let detector: any MaskDetector
    let files: FoundMaskFiles
    let renditionLongEdge: Int
    private var focused: FindTag?
    private struct Memo { var tag: FindTag; var subject: FoundResult?; var people: PeopleResult?; var sky: FoundResult? }
    private var memo: Memo?
    private var context: CIContext?
    private(set) var renditionProxyUsed = false
    struct RegionTrace: Sendable {
        var region: PersonRegion
        var rows: [Int]
        var reason: String
        var events: [String]
    }
    private(set) var peopleTrace: [RegionTrace] = []

    init(detector: any MaskDetector = VisionDetector(), files: FoundMaskFiles = .shared,
         renditionLongEdge: Int = SubjectFinder.renditionLongEdge) {
        self.detector = detector; self.files = files; self.renditionLongEdge = renditionLongEdge
    }

    /// The frame and decode the page shows now; nil when no page is open (a driver's run: every result is taken).
    /// A result whose tag is not this when it lands is dropped, and the memo of another tag goes.
    func focus(_ tag: FindTag?) {
        focused = tag
        if let memo, memo.tag != tag { self.memo = nil }
    }

    // MARK: finding

    /// 主体 (and 背景, the same result with the part's invert): every foreground instance as one mask. `again` is
    /// 重新查找: the detector asked again, whatever the memo holds. Nil where nothing is found.
    func subject(_ source: FindSource, again: Bool = false) async throws -> FoundResult? {
        let tag = source.tag
        if !again, let memo, memo.tag == tag, let kept = memo.subject { return kept }
        let (image, fingerprint) = try rendition(source)
        let found: FoundPicture?
        do { found = try await detector.subject(image) } catch { throw Self.failure(error) }
        try landed(tag)
        guard let found else { return nil }
        let result = Self.result(found, what: .subject, instance: 0, detector: Self.subjectDetector, tag: tag, fingerprint: fingerprint)
        remember(tag) { $0.subject = result }
        return result
    }

    /// 天空: the sky, cleaned (`Sky.cleaned`: a lake's reflection and a snowfield cut away, its edges fitted to the
    /// photograph). `again` as for `subject`. Nil where no sky is found.
    func sky(_ source: FindSource, again: Bool = false) async throws -> FoundResult? {
        let tag = source.tag
        if !again, let memo, memo.tag == tag, let kept = memo.sky { return kept }
        let (image, fingerprint) = try rendition(source)
        let found: FoundPicture?
        do { found = try await detector.sky(image) } catch { throw Self.failure(error) }
        try landed(tag)
        guard let found, let cleaned = Sky.cleaned(found, photograph: image) else { return nil }
        let result = Self.result(cleaned, what: .sky, instance: 0, detector: Self.skyDetector, tag: tag, fingerprint: fingerprint)
        remember(tag) { $0.sky = result }
        return result
    }

    /// 人: each person and 全部人物, with the menu's squares. `again` as for `subject`.
    func people(_ source: FindSource, again: Bool = false) async throws -> PeopleResult {
        let tag = source.tag
        if !again, let memo, memo.tag == tag, let kept = memo.people { return kept }
        peopleTrace = []
        let (image, fingerprint) = try rendition(source)
        let persons: [FoundPicture], all: FoundPicture?
        do {
            persons = try await detector.persons(image)
            all = try await detector.people(image)
        } catch { throw Self.failure(error) }
        try landed(tag)
        // The whole-frame instance request has four slots. On a stage it spends them on the audience, or puts
        // several heads in one instance (mask5, 2026-11-28). Rectangles propose crops; only real mask pixels make rows.
        var regions: [PersonRegion] = []
        do { regions = try await detector.personRegions(image) }
        catch { NSLog("[masks] people rectangles: %@", "\(error)") }
        regions.sort(by:Self.regionLess)
        var candidates = Self.wholePeople(persons, all: all).sorted(by:Self.candidateLess)
        let luma = Self.luminance(image)
        var reasons = [String](repeating:"phantom",count:regions.count)
        var events = [[String]](repeating:[],count:regions.count)
        var blocked: Set<Int> = [], duplicateOf: [Int:Int] = [:], runs = 0
        func accepts(_ c: PersonCandidate, _ i: Int) -> Bool {
            let targets = Self.fullTargets(c.preview,regions:regions)
            return regions[i].kind == .full ? targets == [i] : targets.count < 2 && Self.represents(c.preview,regions[i])
        }
        func trusted(_ c: PersonCandidate) -> Bool {
            Self.fullTargets(c.preview,regions:regions).count < 2 && Self.mixedHeads(c.preview,regions:regions).isEmpty
        }
        // A connected two-person silhouette is merged too. Stage a complete, distinct replacement set before
        // removing a whole-frame parent; overlap of rectangles alone never changes that parent's bytes.
        for parent in candidates {
            let targets = Self.fullTargets(parent.preview,regions:regions)
            guard targets.count >= 2 else { continue }
            let certain = candidates.filter(trusted)
            var staged: [PersonCandidate] = [], complete = true
            for i in targets {
                if certain.contains(where:{ accepts($0,i) }) { continue }
                guard runs < 12 else { complete = false; events[i].append("merged: crop budget"); break }
                runs += 1
                let report = await Self.recoverReport(regions[i],neighbours:regions,image:image,detector:detector,
                                                      accepted:(certain+staged).map(\.picture))
                events[i] += report.events; events[i].append("crop result: " + report.reason); reasons[i] = report.reason
                guard let c = report.candidate, accepts(c,i), !staged.contains(where:{ Self.duplicate(c.preview,$0.preview) }) else {
                    complete = false; break
                }
                staged.append(c); events[i].append("single crop staged for merged parent")
                try landed(tag)
            }
            if complete {
                candidates.removeAll { $0.detector == parent.detector }
                candidates += staged.map { PersonCandidate(picture:$0.picture,detector:$0.detector + ".replaces-merged[" + parent.detector + "]",region:$0.region) }
                for i in targets { events[i].append("merged parent replaced by complete single-person set"); reasons[i] = "represented" }
            } else {
                for i in targets { blocked.insert(i); events[i].append("merged parent retained: complete clean replacement set unavailable"); reasons[i] = "merged" }
            }
        }
        let proposed = regions.indices.sorted { a,b in
            if (regions[a].kind == .full) != (regions[b].kind == .full) { return regions[a].kind == .full }
            let x = Self.prominence(regions[a].body,confidence:regions[a].confidence,luma:luma)
            let y = Self.prominence(regions[b].body,confidence:regions[b].confidence,luma:luma)
            return x == y ? Self.regionLess(regions[a],regions[b]) : x > y
        }
        for i in proposed {
            let region = regions[i]
            guard region.confidence >= 0.5, !region.bounds.isNull, region.bounds.width > 0, region.bounds.height > 0 else {
                events[i].append("phantom: confidence below 0.5 or invalid bounds"); continue
            }
            if region.kind != .full, let j = regions.indices.first(where:{ regions[$0].kind == .full && regions[$0].confidence >= 0.5 && Self.samePerson(regions[$0],region) }) {
                duplicateOf[i] = j; reasons[i] = "duplicate"; events[i].append("duplicate of full-body rectangle \(j+1)"); continue
            }
            if region.kind == .full, let j = regions.indices.first(where:{ $0 < i && regions[$0].kind == .full && regions[$0].confidence >= 0.5 && Self.sameRectangle(regions[$0],region) }) {
                duplicateOf[i] = j; reasons[i] = "duplicate"; events[i].append("duplicate full-body rectangle \(j+1)"); continue
            }
            if blocked.contains(i) { continue }
            let certain = candidates.filter(trusted)
            if certain.contains(where:{ accepts($0,i) }) { reasons[i] = "represented"; continue }
            guard runs < 12 else { events[i].append("phantom: crop budget"); continue }
            runs += 1
            let report = await Self.recoverReport(region,neighbours:regions,image:image,detector:detector,accepted:certain.map(\.picture))
            events[i] += report.events; events[i].append("crop result: " + report.reason); reasons[i] = report.reason
            if let c = report.candidate {
                // The old detached-head failure may have one full-body target plus an audience upper-body target.
                let replaced = candidates.filter { parent in
                    Self.fullTargets(parent.preview,regions:regions).count < 2 && Self.mixedHeads(parent.preview,regions:regions).contains(where:{ Self.samePerson($0,region) })
                }
                candidates.removeAll { parent in replaced.contains(where:{ $0.detector == parent.detector }) }
                let provenance = replaced.isEmpty ? "" : ".replaces-mixed-detached-heads[" + replaced.map(\.detector).joined(separator:"+") + "]"
                candidates.append(PersonCandidate(picture:c.picture,detector:c.detector + provenance,region:region))
            }
            try landed(tag)
        }
        try landed(tag)
        let result = Self.peopleResult(candidates,all:all,tag:tag,fingerprint:fingerprint,
                                       size:PixelSize(width:image.width,height:image.height),luma:luma)
        let previews = result.people.map { Self.capped($0.found.picture,maxLongEdge:256) }
        let rowTargets = previews.map { Self.fullTargets($0,regions:regions) }
        peopleTrace = regions.indices.map { i in
            var j = i
            while let next = duplicateOf[j], next != j { j = next }
            var matching = result.people.indices.filter { row in
                regions[j].kind == .full ? rowTargets[row].contains(j) : Self.represents(previews[row],regions[j])
            }
            let singles = matching.filter { rowTargets[$0].count < 2 }
            var reason = reasons[i]
            if !singles.isEmpty { reason = duplicateOf[i] == nil ? "represented" : "duplicate" }
            else if !matching.isEmpty { reason = "merged" }
            else if reason == "represented" {
                let proposed = candidates.filter { accepts($0,j) }
                if let row = result.people.indices.first(where:{ row in proposed.contains(where:{ Self.duplicate($0.preview,previews[row]) }) }) {
                    reason = "duplicate"; matching = [row]; events[i].append("overlap duplicate of row \(result.people[row].number)")
                } else {
                    reason = result.count >= 8 ? "cap" : "tiny"
                    events[i].append(reason == "cap" ? "ranked below eight-row limit" : "candidate has no retained support")
                }
            }
            return RegionTrace(region:regions[i],rows:matching.map { result.people[$0].number },reason:reason,events:events[i])
        }
        remember(tag) { $0.people = result }
        return result
    }

    // MARK: per-person recovery (no change to the rendition or to the all-person model)

    struct PersonCandidate {
        let picture: FoundPicture
        let detector: String
        let region: PersonRegion?
        let preview: FoundPicture
        let isWhole: Bool
        let pixelKey: String
        init(picture: FoundPicture, detector: String, region: PersonRegion? = nil, isWhole: Bool = false) {
            self.picture = picture; self.detector = detector; self.region = region; self.isWhole = isWhole
            preview = SubjectFinder.capped(picture,maxLongEdge:256)
            pixelKey = "\(picture.width)x\(picture.height):" + SHA256.hash(data:Data(picture.bytes)).map { String(format:"%02x",$0) }.joined()
        }
    }

    /// Canonical ordering is independent of Vision's observation/instance numbering and Swift hash seeds.
    static func regionLess(_ a: PersonRegion, _ b: PersonRegion) -> Bool {
        func key(_ r: PersonRegion) -> [Double] {
            let kind = r.kind == .full ? 0.0 : r.kind == .upper ? 1.0 : 2.0
            return [kind,Double(r.bounds.minX),Double(r.bounds.minY),Double(r.bounds.width),Double(r.bounds.height),-r.confidence]
        }
        for (x,y) in zip(key(a),key(b)) where x != y { return x < y }
        return a.detector < b.detector
    }
    static func candidateLess(_ a: PersonCandidate, _ b: PersonCandidate) -> Bool {
        let x = box(a.preview) ?? MaskRect(x:2,y:2,width:0,height:0), y = box(b.preview) ?? MaskRect(x:2,y:2,width:0,height:0)
        for (u,v) in zip([x.x,x.y,x.width,x.height],[y.x,y.y,y.width,y.height]) where u != v { return u < v }
        return a.pixelKey < b.pixelKey
    }

    /// The former method, kept explicit for the probe's before/after comparison and phantom control.
    static func wholePeople(_ persons: [FoundPicture], all: FoundPicture?) -> [PersonCandidate] {
        guard let all, box(all) != nil else { return [] }
        return persons.enumerated().compactMap { i,p in
            guard box(p) != nil, overlap(p,under:all) >= personOverlap else { return nil }
            return PersonCandidate(picture:p,detector:personDetector + ".whole-slot[\(i+1)]",isWhole:true)
        }
    }

    static func cgRect(_ b: MaskRect) -> CGRect { CGRect(x: b.x, y: b.y, width: b.width, height: b.height) }
    static let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

    /// Count at a bounded resolution; soft fringes do not turn a box or a rectangle into evidence of a person.
    static func insideShare(_ p: FoundPicture, _ rect: CGRect) -> Double {
        let p = capped(p, maxLongEdge: 256)
        var inside = 0, total = 0
        for y in 0..<p.height { for x in 0..<p.width where p.bytes[y * p.width + x] >= 128 {
            total += 1
            if rect.contains(CGPoint(x: (Double(x)+0.5)/Double(p.width), y: (Double(y)+0.5)/Double(p.height))) { inside += 1 }
        }}
        return Double(inside) / Double(max(1, total))
    }
    static func headCoverage(_ p: FoundPicture, _ r: PersonRegion) -> Double {
        let p = capped(p, maxLongEdge: 256), a = r.anchor.intersection(unit)
        guard !a.isNull, a.width > 0, a.height > 0 else { return 0 }
        var covered = 0, count = 0
        for y in max(0, Int(a.minY * Double(p.height)))..<min(p.height, Int(ceil(a.maxY * Double(p.height)))) {
            for x in max(0, Int(a.minX * Double(p.width)))..<min(p.width, Int(ceil(a.maxX * Double(p.width)))) {
                count += 1; if p.bytes[y * p.width + x] >= 128 { covered += 1 }
            }
        }
        return Double(covered) / Double(max(1, count))
    }
    static func agrees(_ p: FoundPicture, _ r: PersonRegion) -> Bool {
        let p = capped(p,maxLongEdge:256)
        guard let b = box(p), b.width * b.height >= 0.0001, headCoverage(p, r) >= 0.08,
              insideShare(p, r.body.insetBy(dx: -r.body.width * 0.5, dy: -r.body.height * 0.6)) >= 0.65 else { return false }
        // A face alone must not suppress a full-body crop. A soft/empty matte must never make a row.
        let height = r.kind == .face ? min(r.bounds.height * 1.2, r.body.intersection(unit).height * 0.4) : r.body.intersection(unit).height * 0.2
        return b.height >= height && b.width >= r.body.width * 0.15
    }

    /// Representation is measured on the head, not instance precision inside a rectangle. A face/upper-body
    /// proposal can lie inside a much larger, perfectly good whole-person mask.
    static func represents(_ p: FoundPicture, _ r: PersonRegion) -> Bool {
        guard headCoverage(p,r) >= 0.4 else { return false }
        return r.kind != .full || (box(p)?.height ?? 0) >= r.body.intersection(unit).height * 0.4
    }

    static func sameRectangle(_ a: PersonRegion, _ b: PersonRegion) -> Bool {
        let intersection = a.bounds.intersection(b.bounds)
        guard !intersection.isNull else { return false }
        let area = intersection.width*intersection.height
        return area/max(0.000001,a.bounds.width*a.bounds.height+b.bounds.width*b.bounds.height-area) >= 0.85
    }
    static func supportArea(_ p: FoundPicture) -> Double {
        Double(p.bytes.filter { $0 >= 128 }.count)/Double(p.width*p.height)
    }
    static func fullTargets(_ p: FoundPicture, regions: [PersonRegion]) -> [Int] {
        let p = capped(p,maxLongEdge:256)
        var hits: [Int] = []
        for (i,r) in regions.enumerated() where r.kind == .full && r.confidence >= 0.5 && !r.bounds.isNull {
            let head = PersonRegion(bounds:CGRect(x:r.bounds.midX-r.bounds.width*0.18,y:r.bounds.minY+r.bounds.height*0.02,
                                                  width:r.bounds.width*0.36,height:r.bounds.height*0.18),confidence:r.confidence,detector:r.detector,kind:.face)
            let area = max(0.000001,r.body.intersection(unit).width*r.body.intersection(unit).height)
            guard headCoverage(p,head) >= 0.35, supportArea(p)*insideShare(p,r.body)/area >= 0.035 else { continue }
            if !hits.contains(where:{ sameRectangle(regions[$0],r) }) { hits.append(i) }
        }
        return hits
    }
    static func duplicate(_ a: FoundPicture, _ b: FoundPicture) -> Bool {
        max(overlap(a,under:b),overlap(b,under:a)) >= 0.65
    }
    static func tiny(_ p: FoundPicture, region r: PersonRegion) -> Bool {
        let p = capped(p,maxLongEdge:256), body = r.body.intersection(unit)
        guard let b = box(p), !body.isNull else { return true }
        let minimumHeight = r.kind == .face ? min(r.bounds.height*1.2,body.height*0.4) : body.height*(r.kind == .upper ? 0.35 : 0.3)
        return b.height < minimumHeight || supportArea(p) < max(0.0001,body.width*body.height*0.025)
    }

    static func fragment(_ p: FoundPicture, accepted: [FoundPicture]) -> Bool {
        let p = capped(p,maxLongEdge:256)
        for other in accepted {
            let a = placed(other,in:unit,width:p.width,height:p.height)
            var overlapMass = 0.0, mass = 0.0
            for i in p.bytes.indices where p.bytes[i] >= 128 {
                mass += Double(p.bytes[i]); overlapMass += Double(min(p.bytes[i],a.bytes[i]))
            }
            let oldMass = a.bytes.reduce(0.0) { $0+Double($1)/255 }/Double(a.bytes.count)
            if mass > 0, overlapMass/mass >= 0.55, supportArea(p) < oldMass*0.25 { return true }
        }
        return false
    }

    /// Native-grid components, without a rectangular gate or a coarse label map projected onto soft pixels.
    /// Every byte in a selected component is retained, including its nonzero fringe.
    static func components(_ p: FoundPicture, threshold: UInt8 = 1) -> [[Int]] {
        var seen = [Bool](repeating:false,count:p.bytes.count), out: [[Int]] = []
        for start in p.bytes.indices where p.bytes[start] >= threshold && !seen[start] {
            var c = [start], cursor = 0; seen[start] = true
            while cursor < c.count {
                let i = c[cursor], x = i%p.width, y = i/p.width; cursor += 1
                for yy in max(0,y-1)...min(p.height-1,y+1) { for xx in max(0,x-1)...min(p.width-1,x+1) {
                    let j = yy*p.width+xx
                    if !seen[j], p.bytes[j] >= threshold { seen[j] = true; c.append(j) }
                }}
            }
            out.append(c)
        }
        return out
    }
    static func targetComponent(_ p: FoundPicture, anchor: CGRect) -> FoundPicture? {
        var best: [Int] = [], score = 0
        for c in components(p) {
            let seed = c.filter { i in p.bytes[i] >= 128 && anchor.contains(CGPoint(x:(Double(i%p.width)+0.5)/Double(p.width),y:(Double(i/p.width)+0.5)/Double(p.height))) }.count
            if seed >= 2, c.filter({ p.bytes[$0] >= 128 }).count >= 12, seed > score { score = seed; best = c }
        }
        guard !best.isEmpty else { return nil }
        var bytes = [UInt8](repeating:0,count:p.bytes.count)
        for i in best { bytes[i] = p.bytes[i] }
        return FoundPicture(width:p.width,height:p.height,bytes:bytes)
    }

    /// Conservative replacement evidence: two substantial detached head components, independently corroborated
    /// by different human proposals. A full connected body is never declared bad merely because boxes overlap.
    static func mixedHeads(_ p: FoundPicture, regions: [PersonRegion]) -> [PersonRegion] {
        let total = p.bytes.filter { $0 >= 128 }.count
        let eligible = regions.filter { $0.kind != .face && $0.confidence >= 0.5 && !$0.bounds.isNull }
        var heads: [PersonRegion] = []
        for c in components(p,threshold:128) where c.filter({ p.bytes[$0] >= 128 }).count >= max(8,total/10) {
            var bytes = [UInt8](repeating:0,count:p.bytes.count)
            for i in c { bytes[i] = p.bytes[i] }
            let part = FoundPicture(width:p.width,height:p.height,bytes:bytes)
            guard let b = box(part), let r = eligible.max(by: { headCoverage(part,$0) < headCoverage(part,$1) }),
                  headCoverage(part,r) >= 0.3, b.height < r.body.height * 0.75,
                  abs(b.y-r.anchor.minY) < r.anchor.height else { continue }
            if !heads.contains(where:{ samePerson($0,r) }) { heads.append(r) }
        }
        return heads.count >= 2 ? heads : []
    }

    /// Alpha subtraction, never box ownership. A fully accepted foreground pixel cannot be taken by a new row.
    static func subtract(_ p: FoundPicture, accepted: [FoundPicture]) -> FoundPicture {
        var coverage = [UInt8](repeating:0,count:p.bytes.count)
        for mask in accepted {
            let a = placed(mask,in:unit,width:p.width,height:p.height)
            for i in coverage.indices { coverage[i] = max(coverage[i],a.bytes[i]) }
        }
        let bytes = p.bytes.indices.map { UInt8((Int(p.bytes[$0])*(255-Int(coverage[$0]))+127)/255) }
        return FoundPicture(width:p.width,height:p.height,bytes:bytes)
    }

    /// Count solid coverage in the two outer texel bands, ignoring edges that coincide with the photograph.
    /// This is also the probe's per-row inner-crop-border check. Any nonzero count requires retry or rejection.
    static func innerCropEdges(_ p: FoundPicture, rect: CGRect) -> Int {
        var edges = 0
        if rect.minX > 0.000001, (0..<p.height).contains(where:{ y in (0..<min(2,p.width)).contains { p.bytes[y*p.width+$0] >= 128 } }) { edges += 1 }
        if rect.maxX < 0.999999, (0..<p.height).contains(where:{ y in (max(0,p.width-2)..<p.width).contains { p.bytes[y*p.width+$0] >= 128 } }) { edges += 1 }
        if rect.minY > 0.000001, (0..<min(2,p.height)).contains(where:{ y in (0..<p.width).contains { p.bytes[y*p.width+$0] >= 128 } }) { edges += 1 }
        if rect.maxY < 0.999999, (max(0,p.height-2)..<p.height).contains(where:{ y in (0..<p.width).contains { p.bytes[y*p.width+$0] >= 128 } }) { edges += 1 }
        return edges
    }
    static func samePerson(_ a: PersonRegion, _ b: PersonRegion) -> Bool {
        let x = abs(a.anchor.midX - b.anchor.midX), y = abs(a.anchor.minY - b.anchor.minY)
        return x < min(a.body.width, b.body.width) * 0.35 && y < min(a.body.height, b.body.height) * 0.25
    }

    /// Bilinear paste into S. The crop is top-left CGImage coordinates; no CI/Vision Y conversion here.
    static func placed(_ p: FoundPicture, in rect: CGRect, width: Int, height: Int) -> FoundPicture {
        if rect == unit, p.width == width, p.height == height { return p }
        var out = [UInt8](repeating: 0, count: width * height)
        let bounds = CGRect(x: rect.minX * Double(width), y: rect.minY * Double(height),
                            width: rect.width * Double(width), height: rect.height * Double(height))
        for y in max(0, Int(bounds.minY))..<min(height, Int(ceil(bounds.maxY))) {
            for x in max(0, Int(bounds.minX))..<min(width, Int(ceil(bounds.maxX))) {
                let u = min(max(((Double(x)+0.5-bounds.minX)/bounds.width)*Double(p.width)-0.5, 0), Double(p.width-1))
                let v = min(max(((Double(y)+0.5-bounds.minY)/bounds.height)*Double(p.height)-0.5, 0), Double(p.height-1))
                let x0 = Int(u), y0 = Int(v), x1 = min(x0+1,p.width-1), y1 = min(y0+1,p.height-1), tx = u-Double(x0), ty = v-Double(y0)
                let top = Double(p.bytes[y0*p.width+x0])*(1-tx)+Double(p.bytes[y0*p.width+x1])*tx
                let bot = Double(p.bytes[y1*p.width+x0])*(1-tx)+Double(p.bytes[y1*p.width+x1])*tx
                out[y*width+x] = UInt8((top*(1-ty)+bot*ty).rounded())
            }
        }
        return FoundPicture(width: width, height: height, bytes: out)
    }
    struct RecoveryReport {
        var candidate: PersonCandidate?
        var reason: String
        var events: [String]
    }
    static func recover(_ r: PersonRegion, neighbours: [PersonRegion], image: CGImage, detector: any MaskDetector,
                        accepted: [FoundPicture] = []) async -> PersonCandidate? {
        await recoverReport(r,neighbours:neighbours,image:image,detector:detector,accepted:accepted).candidate
    }
    static func recoverReport(_ r: PersonRegion, neighbours: [PersonRegion], image: CGImage, detector: any MaskDetector,
                              accepted: [FoundPicture] = []) async -> RecoveryReport {
        let body = r.body, photo = CGRect(x:0,y:0,width:image.width,height:image.height)
        let bodyPixels = CGRect(x:body.minX*Double(image.width),y:body.minY*Double(image.height),
                                width:body.width*Double(image.width),height:body.height*Double(image.height))
        var pixels = bodyPixels.insetBy(dx:-bodyPixels.width*0.15,dy:-bodyPixels.height*0.08).integral.intersection(photo)
        var expanded = false, tightened = false, reason = "phantom", events: [String] = []
        for attempt in 0..<3 {
            guard pixels.width >= 8, pixels.height >= 8, let crop = image.cropping(to:pixels) else { break }
            let rect = CGRect(x:pixels.minX/Double(image.width),y:pixels.minY/Double(image.height),width:pixels.width/Double(image.width),height:pixels.height/Double(image.height))
            events.append(String(format:"attempt=%d inputS=(%.6f,%.6f,%.6f,%.6f) pixels=%dx%d",attempt,rect.minX,rect.minY,rect.width,rect.height,Int(pixels.width),Int(pixels.height)))
            let anchor = CGRect(x:(r.anchor.minX-rect.minX)/rect.width,y:(r.anchor.minY-rect.minY)/rect.height,width:r.anchor.width/rect.width,height:r.anchor.height/rect.height)
            reason = "phantom"
            var hitBorder = false, hitMerged = false, actualMerged = false, hitTiny = false, hitDuplicate = false
            func best(_ masks: [FoundPicture], name: String) -> PersonCandidate? {
                var choices: [(PersonCandidate,Double)] = []
                for (i,p) in masks.enumerated() {
                    let pasted = placed(p,in:rect,width:image.width,height:image.height)
                    let remaining = subtract(pasted,accepted:accepted)
                    let x0 = Int(pixels.minX), y0 = Int(pixels.minY), w = Int(pixels.width), h = Int(pixels.height)
                    var bytes = [UInt8](repeating:0,count:w*h)
                    for y in 0..<h { bytes.replaceSubrange(y*w..<(y+1)*w,with:remaining.bytes[(y0+y)*image.width+x0..<(y0+y)*image.width+x0+w]) }
                    let label = "attempt=\(attempt) \(name) slot=\(i+1)"
                    guard let part = targetComponent(FoundPicture(width:w,height:h,bytes:bytes),anchor:anchor) else {
                        reason = supportArea(pasted) > 0 && supportArea(remaining) < supportArea(pasted)*0.2 ? "duplicate" : "phantom"
                        if reason == "duplicate" { hitDuplicate = true }
                        events.append(label + " " + reason + ": no remaining target component"); continue
                    }
                    if innerCropEdges(part,rect:rect) > 0 { hitBorder = true; reason = "edge"; events.append(label + " edge"); continue }
                    let picture = placed(part,in:rect,width:image.width,height:image.height), preview = capped(picture,maxLongEdge:256)
                    if tiny(preview,region:r) || fragment(preview,accepted:accepted) { hitTiny = true; reason = "tiny"; events.append(label + " tiny/fragment: support=\(supportArea(preview))"); continue }
                    guard agrees(preview,r) else { reason = "phantom"; events.append(label + " phantom: target disagreement"); continue }
                    let targets = fullTargets(preview,regions:neighbours)
                    if targets.count >= 2 { hitMerged = true; actualMerged = true; reason = "merged"; events.append(label + " merged full-body rectangles=" + targets.map { String($0+1) }.joined(separator:",")); continue }
                    // A single-person crop must not be assigned to the wrong full-body target.
                    if r.kind == .full {
                        guard let j = targets.first else { reason = "phantom"; events.append(label + " phantom: no full-body head-core support"); continue }
                        if !sameRectangle(neighbours[j],r) { hitMerged = true; reason = "phantom"; events.append(label + " phantom: wrong performer, retry tighter context"); continue }
                    }
                    let coordinates = String(format:"%.6f,%.6f,%.6f,%.6f",rect.minX,rect.minY,rect.width,rect.height)
                    let c = PersonCandidate(picture:picture,detector:name + ".crop-slot[\(i+1)].cropS[" + coordinates + "].retry[\(attempt)].native-component.mask-subtract[" + r.detector + "]",region:r)
                    choices.append((c,headCoverage(preview,r)))
                }
                return choices.max(by:{ a,b in a.1 == b.1 ? candidateLess(b.0,a.0) : a.1 < b.1 })?.0
            }
            do { if let p = best(try await detector.persons(crop),name:personDetector) { return RecoveryReport(candidate:p,reason:"represented",events:events) } }
            catch { events.append("phantom: crop instances error \(error)"); NSLog("[masks] people crop instances: %@", "\(error)") }
            do { if let p = try await detector.people(crop), let c = best([p],name:peopleDetector) { return RecoveryReport(candidate:c,reason:"represented",events:events) } }
            catch { events.append("phantom: crop segmentation error \(error)"); NSLog("[masks] people crop segmentation: %@", "\(error)") }
            if hitBorder && !expanded {
                expanded = true; pixels = pixels.insetBy(dx:-pixels.width*0.5,dy:-pixels.height*0.5).integral.intersection(photo)
                events.append("edge: enlarge once"); continue
            }
            if hitMerged && !tightened {
                tightened = true; pixels = bodyPixels.insetBy(dx:-bodyPixels.width*0.03,dy:-bodyPixels.height*0.03).integral.intersection(photo)
                events.append("merged/wrong-target: tighter context retry"); continue
            }
            if hitBorder { reason = "edge" }
            else if actualMerged { reason = "merged" }
            else if hitTiny { reason = "tiny" }
            else if hitDuplicate { reason = "duplicate" }
            break
        }
        return RecoveryReport(candidate:nil,reason:reason,events:events)
    }

    /// Small sRGB luminance picture for ranking only; detection sees the original rendition, unchanged.
    static func luminance(_ image: CGImage) -> FoundPicture {
        let k = 256.0/Double(max(image.width,image.height)), w = max(1,Int(Double(image.width)*k)), h = max(1,Int(Double(image.height)*k))
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let b = c.data!.assumingMemoryBound(to: UInt8.self)
        return FoundPicture(width: w, height: h, bytes: (0..<(w*h)).map { UInt8((0.2126*Double(b[$0*4])+0.7152*Double(b[$0*4+1])+0.0722*Double(b[$0*4+2])).rounded()) })
    }
    static func prominence(_ rect: CGRect, confidence: Double, luma: FoundPicture) -> Double {
        let r = rect.intersection(unit)
        guard !r.isNull, r.width > 0, r.height > 0 else { return 0 }
        var light = 0.0, edge = 0.0, n = 0.0
        for y in max(0,Int(r.minY*Double(luma.height)))..<min(luma.height,Int(ceil(r.maxY*Double(luma.height)))) {
            for x in max(0,Int(r.minX*Double(luma.width)))..<min(luma.width,Int(ceil(r.maxX*Double(luma.width)))) {
                let v = Double(luma.bytes[y*luma.width+x])/255
                light += v; edge += abs(v - Double(luma.bytes[y*luma.width+min(x+1,luma.width-1)])/255); n += 1
            }
        }
        return sqrt(r.width*r.height) * confidence * pow(0.15 + light/max(1,n), 2) * (0.5 + 4*edge/max(1,n))
    }
    static func peopleResult(_ candidates: [PersonCandidate], all: FoundPicture?, tag: FindTag, fingerprint: String,
                             size: PixelSize, luma: FoundPicture) -> PeopleResult {
        var unique: [PersonCandidate] = []
        let ordered = candidates.enumerated().sorted { a,b in
            a.element.isWhole == b.element.isWhole ? candidateLess(a.element,b.element) : a.element.isWhole
        }
        for (_,c) in ordered {
            guard box(c.preview) != nil, !unique.contains(where:{ other in
                max(overlap(c.preview,under:other.preview),overlap(other.preview,under:c.preview)) >= 0.65
            }) else { continue }
            unique.append(c)
        }
        var kept = Array(unique.enumerated().sorted { a,b in
            func rank(_ c: PersonCandidate) -> Double { prominence(c.region?.body ?? box(c.preview).map(cgRect) ?? .zero,
                                                                 confidence:c.region?.confidence ?? 0.5,luma:luma) }
            let x = rank(a.element), y = rank(b.element)
            return x == y ? candidateLess(a.element,b.element) : x > y
        }.prefix(8).map(\.element))
        kept.sort { a,b in
            let x = a.region?.anchor.midX ?? cgRect(box(a.preview)!).midX, y = b.region?.anchor.midX ?? cgRect(box(b.preview)!).midX
            return x == y ? candidateLess(a,b) : x < y
        }
        let people = kept.enumerated().map { i,c in
            let r = result(c.isWhole ? c.picture : placed(c.picture,in:unit,width:size.width,height:size.height), what: .person, instance:i+1,
                           detector:c.detector + ".rows-left-to-right.4", tag:tag, fingerprint:fingerprint)
            return PeopleResult.Person(number:i+1, found:r, thumbnail:headSquare(c.preview,in:size))
        }
        var union = all.map { placed($0,in:unit,width:size.width,height:size.height) }
        for p in people {
            let picture = placed(p.found.picture,in:unit,width:size.width,height:size.height)
            if union == nil { union = picture }
            else { for i in union!.bytes.indices { union!.bytes[i] = max(union!.bytes[i],picture.bytes[i]) } }
        }
        let allResult = union.flatMap { p -> FoundResult? in
            guard box(p) != nil else { return nil }
            let names = Array(Set(kept.map(\.detector))).sorted().joined(separator:"+")
            return result(p,what:.people,instance:0,detector:people.isEmpty ? peopleDetector : "Union[" + (all == nil ? "" : peopleDetector + "+") + names + "]",tag:tag,fingerprint:fingerprint)
        }
        return PeopleResult(tag:tag,all:allResult,people:people)
    }

    // MARK: keeping

    /// A found result kept as the frame's file (`FoundMaskFiles.write`), and the part that names it: 背景 is the same
    /// file with the part's invert. Throws `FoundMaskFiles.Failure` where it cannot be written.
    func part(_ found: FoundResult, background: Bool = false, join: MaskPart.Join = .add) async throws -> MaskPart {
        let asset = try await files.write(found.picture, found.mask, frame: found.tag.frame)
        var mask = found.mask
        mask.invert = background
        return MaskPart.found(mask, asset: asset, join: join)
    }

    // MARK: the tag

    private func landed(_ tag: FindTag) throws {
        if let focused, focused != tag { throw Failure.dropped }
    }

    private func remember(_ tag: FindTag, _ change: (inout Memo) -> Void) {
        var m = memo?.tag == tag ? memo! : Memo(tag: tag)
        change(&m)
        memo = m
    }

    static func failure(_ error: Error) -> Failure {
        if let f = error as? Failure { return f }
        if #available(iOS 18.0, macOS 15.0, macCatalyst 18.0, *), let v = error as? VisionError {
            switch v {
            case .unsupportedComputeDevice(let s), .unsupportedComputeStage(let s), .unsupportedRequest(let s),
                 .unsupportedRevision(let s), .invalidModel(let s): return .unavailable(s)
            default: return .failed("\(v)")
            }
        }
        let ns = error as NSError
        if ns.domain == VNErrorDomain, [VNErrorCode.unsupportedRevision.rawValue, VNErrorCode.unsupportedRequest.rawValue,
                                         VNErrorCode.unsupportedComputeStage.rawValue, VNErrorCode.unsupportedComputeDevice.rawValue,
                                         VNErrorCode.notImplemented.rawValue].contains(ns.code) {
            return .unavailable(ns.localizedDescription)
        }
        return .failed("\(error)")
    }

    // MARK: the result

    /// A detector's picture as a result: capped at L_c, its provenance, its box.
    static func result(_ picture: FoundPicture, what: FoundMask.What, instance: Int, detector: String, tag: FindTag,
                       fingerprint: String) -> FoundResult {
        let pic = capped(picture)
        let mask = FoundMask(what: what, instance: instance, invert: false, width: pic.width, height: pic.height,
                             detector: detector, revision: revision, system: system, fingerprint: fingerprint,
                             decodeGeometry: tag.geometry)
        return FoundResult(tag: tag, mask: mask, picture: pic, box: box(pic))
    }

    /// The system the detector ran on: "Version 27.0.1 (Build 26A434)".
    static var system: String { ProcessInfo.processInfo.operatingSystemVersionString }

    /// A picture no larger than L_c on its long edge: averaged down by whole areas where it is larger (never seen
    /// from these requests at a rendition of 4096 or less; said, not assumed).
    static func capped(_ p: FoundPicture, maxLongEdge: Int = SubjectFinder.maxLongEdge) -> FoundPicture {
        let long = max(p.width, p.height)
        guard long > maxLongEdge else { return p }
        let k = Double(maxLongEdge) / Double(long)
        let w = max(1, Int((Double(p.width) * k).rounded())), h = max(1, Int((Double(p.height) * k).rounded()))
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let y0 = y * p.height / h, y1 = max(y0 + 1, (y + 1) * p.height / h)
            for x in 0..<w {
                let x0 = x * p.width / w, x1 = max(x0 + 1, (x + 1) * p.width / w)
                var sum = 0
                for yy in y0..<y1 { for xx in x0..<x1 { sum += Int(p.bytes[yy * p.width + xx]) } }
                out[y * w + x] = UInt8((Double(sum) / Double((y1 - y0) * (x1 - x0))).rounded())
            }
        }
        return FoundPicture(width: w, height: h, bytes: out)
    }

    /// The box of the texels at ½ or more, in S; nil where there are none.
    static func box(_ p: FoundPicture) -> MaskRect? {
        var x0 = p.width, y0 = p.height, x1 = -1, y1 = -1
        for y in 0..<p.height {
            let row = y * p.width
            for x in 0..<p.width where p.bytes[row + x] >= 128 {
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
            }
        }
        guard x1 >= 0 else { return nil }
        let w = Double(p.width), h = Double(p.height)
        return MaskRect(x: Double(x0) / w, y: Double(y0) / h, width: Double(x1 - x0 + 1) / w, height: Double(y1 - y0 + 1) / h)
    }

    /// **The phantom person** (M1c step 0d): on a street with nobody in it (`SampleSources/scene_raw_srgb.jpg`) the
    /// per-person request answered one soft "person" over the cars while 全部人物 — the segmentation, another model —
    /// was empty. So an instance is a person only where 全部人物 lies over it: **the share of the instance's covered
    /// texels (≥ ½) at which 全部人物, sampled at the same place in S, is ≥ ½, at least `personOverlap`**. 全部人物
    /// empty: nobody. Measured (`found_mask_selftest --shares`, section K, this Mac 2026-11-13, `plain_bund.jpg` and
    /// `tools/subject_find.sh`'s eight photographs): the 16 people's shares are 0.658–1.000 (a person half behind
    /// another is the low one); the two phantoms' are 0.000 — the street's cars, and on `032_GFX100RF…DSCF1220.RAF` a
    /// flock of pigeons (looked at: `build/masks-check/found/…/person-1-over.png`). 0.25 is far from both.
    // This veto remains for whole-frame instances only. A crop validated against an independent human/face
    // anchor must not be thrown away because the whole-frame matte missed that distant person.
    static let personOverlap = 0.25

    /// The share of `instance`'s texels at ½ or more under which `all` (any size, stretched over S) is ½ or more; 0
    /// where the instance covers nothing.
    static func overlap(_ instance: FoundPicture, under all: FoundPicture) -> Double {
        var covered = 0, under = 0
        for y in 0..<instance.height {
            let ay = min(all.height - 1, Int((Double(y) + 0.5) / Double(instance.height) * Double(all.height)))
            for x in 0..<instance.width where instance.bytes[y * instance.width + x] >= 128 {
                covered += 1
                let ax = min(all.width - 1, Int((Double(x) + 0.5) / Double(instance.width) * Double(all.width)))
                if all.bytes[ay * all.width + ax] >= 128 { under += 1 }
            }
        }
        return covered == 0 ? 0 : Double(under) / Double(covered)
    }

    /// Menu-only head/shoulders framing. Upper-mask quantiles ignore an outstretched arm that moves the box centre;
    /// the crop size follows upper silhouette width and person height, never the whole standing person's long side.
    static func headSquare(_ picture: FoundPicture, in size: PixelSize) -> MaskRect {
        let p = capped(picture,maxLongEdge:256)
        guard let b = box(p) else { return square(MaskRect(x:0,y:0,width:1,height:1),in:size) }
        var columns = [Double](repeating:0,count:p.width)
        let top = max(0,Int((b.y*Double(p.height)).rounded()))
        let bottom = min(p.height,max(top+1,Int(ceil((b.y+b.height*0.24)*Double(p.height)))))
        for y in top..<bottom { for x in 0..<p.width where p.bytes[y*p.width+x] >= 128 {
            columns[x] += Double(p.bytes[y*p.width+x])
        }}
        let total = columns.reduce(0,+)
        func quantile(_ fraction: Double) -> Double {
            var sum = 0.0
            for x in columns.indices { sum += columns[x]; if sum >= total*fraction { return Double(x)+0.5 } }
            return (b.x+b.width/2)*Double(p.width)
        }
        let W = Double(size.width), H = Double(size.height)
        let upperWidth = (quantile(0.9)-quantile(0.1)+1)/Double(p.width)*W
        let side = min(W,H,b.height*H*1.15,max(upperWidth*1.7,b.height*H*0.2))
        let cx = quantile(0.5)/Double(p.width)*W
        return MaskRect(x:min(max(cx-side/2,0),W-side)/W,
                        y:min(max(b.y*H-side*0.08,0),H-side)/H,width:side/W,height:side/H)
    }

    /// A square of the photograph's pixels round `box` (10 % beyond its longer side), moved inside the picture and no
    /// larger than its shorter side: the menu's thumbnail of a person.
    static func square(_ box: MaskRect, in size: PixelSize) -> MaskRect {
        let W = Double(size.width), H = Double(size.height)
        let side = min(max(box.width * W, box.height * H) * 1.1, min(W, H))
        let cx = (box.x + box.width / 2) * W, cy = (box.y + box.height / 2) * H
        let x = min(max(cx - side / 2, 0), W - side), y = min(max(cy - side / 2, 0), H - side)
        return MaskRect(x: x / W, y: y / H, width: side / W, height: side / H)
    }

    // MARK: the rendition

    /// The source in S, display-referred, 8-bit sRGB, at `renditionLongEdge` at most; and its fingerprint (32 hex of
    /// SHA-256 over its RGBA bytes — what the detector was handed, exactly).
    func rendition(_ source: FindSource) throws -> (CGImage, String) {
        let ctx = readied()
        defer { ctx.clearCaches() }
        let edge = renditionLongEdge
        var image: CIImage
        var sourcePixels: Double? = nil
        renditionProxyUsed = false
        if source.isRAW {
            if let proxy = source.proxy, let kept = RawProxy.read(proxy), max(kept.header.width, kept.header.height) >= edge {
                renditionProxyUsed = true
                image = RawExposure.scaled(RawProxy.image(kept.header, pixels: kept.pixels), toLongEdge: edge)
            } else {
                guard let prepared = RawExposure.prepare(source.url, settings: source.decode, longEdge: edge) else {
                    throw Failure.noSource(source.url.lastPathComponent)
                }
                image = prepared.image
                sourcePixels = prepared.sourcePixels
            }
        } else {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceThumbnailMaxPixelSize: edge,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceShouldCacheImmediately: true]
            guard let s = CGImageSourceCreateWithURL(source.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let small = CGImageSourceCreateThumbnailAtIndex(s, 0, options as CFDictionary) else {
                throw Failure.noSource(source.url.lastPathComponent)
            }
            image = CIImage(cgImage: small)
        }
        let extent = image.extent.integral
        let w = Int(extent.width), h = Int(extent.height)
        guard w > 0, h > 0 else { throw Failure.noSource("an empty picture") }
        image = image.transformed(by: .init(translationX: -extent.origin.x, y: -extent.origin.y))
        let rowBytes = w * 4
        var bytes = [UInt8](repeating: 0, count: rowBytes * h)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        // In bands, as `FrameDecoder` renders a RAW made smaller: 2 MP of the decode a band (its header's measure).
        let bands = min(h, max(1, Int(((sourcePixels ?? 0) / 2_000_000).rounded(.up)), Int((Double(w * h) / 4_000_000).rounded(.up))))
        bytes.withUnsafeMutableBytes { raw in
            for b in 0..<bands {
                autoreleasepool {
                    let r0 = h * b / bands, r1 = h * (b + 1) / bands
                    ctx.render(image, toBitmap: raw.baseAddress! + r0 * rowBytes, rowBytes: rowBytes,
                               bounds: CGRect(x: 0, y: h - r1, width: w, height: r1 - r0), format: .RGBA8, colorSpace: srgb)
                }
            }
        }
        var hash = SHA256()
        bytes.withUnsafeBytes { hash.update(bufferPointer: $0) }
        let fingerprint = hash.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes, space: srgb,
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider,
                               decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw Failure.noSource("the rendition")
        }
        return (cg, fingerprint)
    }

    private func readied() -> CIContext {
        if let context { return context }
        let c = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
                                    .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false, .highQualityDownsample: true])
        context = c
        return c
    }
}

// MARK: - Vision

/// The three requests, revision 1 pinned (`SubjectFinder`'s header).
struct VisionDetector: MaskDetector {
    func subject(_ image: CGImage) async throws -> FoundPicture? {
        guard #available(iOS 18.0, macOS 15.0, macCatalyst 18.0, *) else { throw SubjectFinder.Failure.unavailable("this system") }
        let handler = ImageRequestHandler(image)
        guard let o = try await handler.perform(GenerateForegroundInstanceMaskRequest(.revision1)), !o.allInstances.isEmpty else { return nil }
        return try Self.picture(o.generateScaledMask(for: o.allInstances, scaledToImageFrom: handler))
    }

    func persons(_ image: CGImage) async throws -> [FoundPicture] {
        guard #available(iOS 18.0, macOS 15.0, macCatalyst 18.0, *) else { throw SubjectFinder.Failure.unavailable("this system") }
        let handler = ImageRequestHandler(image)
        guard let o = try await handler.perform(GeneratePersonInstanceMaskRequest(.revision1)) else { return [] }
        return try o.allInstances.sorted().map { try Self.picture(o.generateScaledMask(for: IndexSet(integer: $0), scaledToImageFrom: handler)) }
    }

    /// 全部人物 through the Objective-C request, `VNGeneratePersonSegmentationRequest` (the same model, revision 1
    /// pinned, `.accurate`): the Swift request's matte can be read as pixels only through `pixelBuffer` (macOS 27) or
    /// `cgImage`, which came back 32 bits a pixel here for an 8-bit request (measured 2026-11-13) — a conversion this
    /// would have to undo. The `VN…` observation hands the `CVPixelBuffer` itself, on every system the app runs on.
    func people(_ image: CGImage) async throws -> FoundPicture? {
        let request = VNGeneratePersonSegmentationRequest()
        request.revision = VNGeneratePersonSegmentationRequestRevision1
        request.qualityLevel = .accurate
        request.outputPixelFormat = kCVPixelFormatType_OneComponent8
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        guard let o = request.results?.first else { return nil }
        return try Self.picture(o.pixelBuffer)
    }

    func personRegions(_ image: CGImage) async throws -> [PersonRegion] {
        var regions: [PersonRegion] = []
        // VN rectangles are bottom-left. Convert exactly once; CGImage crops and FoundPicture rows are top-left.
        func bounds(_ r: CGRect) -> CGRect { CGRect(x:r.minX,y:1-r.maxY,width:r.width,height:r.height).intersection(SubjectFinder.unit) }
        for upper in [false,true] {
            let r = VNDetectHumanRectanglesRequest(); r.upperBodyOnly = upper
            do {
                try VNImageRequestHandler(cgImage:image).perform([r])
                for o in r.results ?? [] {
                    let p = PersonRegion(bounds:bounds(o.boundingBox),confidence:Double(o.confidence),
                        detector:"VNDetectHumanRectanglesRequest.\(upper ? "upper" : "full").r\(r.revision)",kind:upper ? .upper : .full)
                    regions.append(p)
                }
            } catch { NSLog("[masks] people rectangles: %@", "\(error)") }
        }
        let faces = VNDetectFaceRectanglesRequest()
        do {
            try VNImageRequestHandler(cgImage:image).perform([faces])
            for o in faces.results ?? [] {
                let p = PersonRegion(bounds:bounds(o.boundingBox),confidence:Double(o.confidence),
                    detector:"VNDetectFaceRectanglesRequest.r\(faces.revision)",kind:.face)
                regions.append(p)
            }
        } catch { NSLog("[masks] people faces: %@", "\(error)") }
        return regions
    }

    /// 天空 through `VNGenerateSkySegmentationRequest`, a class Vision exports (its `.tbd`, and the runtime of macOS 27.2,
    /// 2026-12-21) that neither its headers nor its Swift interface declare: asked for by name, never linked against, so
    /// a system without it builds and runs and its 天空 stands down as "not available on this Mac". Revision 1 pinned,
    /// as the others (the only one it lists here). Quality 0 answers at the image's size with its edges already refined
    /// (half-float); 1 answers the model's 512 × 384 (measured `tools/sky_mask_selftest`'s Vision cases' first run,
    /// 0.35–0.45 s cold, 0.03–0.06 s warm at 800–2048 px on an M1 Max under load).
    func sky(_ image: CGImage) async throws -> FoundPicture? {
        guard let request = Self.skyRequestClass, request.supportedRevisions.contains(SubjectFinder.revision),
              request.instancesRespond(to: NSSelectorFromString("setQualityLevel:")) else {
            throw SubjectFinder.Failure.unavailable("VNGenerateSkySegmentationRequest revision 1 is not on this system")
        }
        let r = request.init()
        r.revision = SubjectFinder.revision
        r.setValue(0, forKey: "qualityLevel")
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([r])
        guard let o = r.results?.first as? VNPixelBufferObservation else { return nil }
        return try Self.picture(o.pixelBuffer)
    }

    /// The request's class where this system's Vision has it (`VNImageRequestHandler` named first, so Vision is loaded
    /// before the class is looked up by name).
    static var skyRequestClass: VNImageBasedRequest.Type? {
        _ = VNImageRequestHandler.self
        return NSClassFromString("VNGenerateSkySegmentationRequest") as? VNImageBasedRequest.Type
    }
    static var skyAvailable: Bool { skyRequestClass?.supportedRevisions.contains(SubjectFinder.revision) ?? false }

    /// IEEE half as float, by its bits (`Float16` is not on an Intel Mac).
    static func float(half h: UInt16) -> Float {
        let sign: Float = h & 0x8000 != 0 ? -1 : 1
        let e = Int((h >> 10) & 0x1f), m = Float(h & 0x3ff)
        if e == 0 { return sign * m * powf(2, -24) }
        if e == 31 { return m == 0 ? sign * .infinity : .nan }
        return sign * (1 + m / 1024) * powf(2, Float(e - 15))
    }

    /// A one-component mask (8-bit, 16-bit half or 32-bit float) as 8 bits, rows tight: v ↦ round(255 · clamp(v, 0, 1)).
    static func picture(_ b: CVPixelBuffer) throws -> FoundPicture {
        CVPixelBufferLockBaseAddress(b, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
        guard let base = CVPixelBufferGetBaseAddress(b) else { throw SubjectFinder.Failure.failed("an empty mask") }
        var out = [UInt8](repeating: 0, count: w * h)
        switch CVPixelBufferGetPixelFormatType(b) {
        case kCVPixelFormatType_OneComponent8:
            // Through the array's own buffer: `&out[y * w]` hands memcpy a pointer Swift promises for one element only
            // (an inout to the subscript), and w bytes written through it were the heap corruption two `--masks-check`
            // runs crashed on after 人 (2026-11-13: "memory corruption of free block", in the next view's CALayer).
            out.withUnsafeMutableBytes { dst in
                for y in 0..<h { memcpy(dst.baseAddress! + y * w, base + y * row, w) }
            }
        case kCVPixelFormatType_OneComponent32Float:
            for y in 0..<h {
                let r = (base + y * row).assumingMemoryBound(to: Float.self)
                for x in 0..<w { out[y * w + x] = UInt8((min(max(r[x], 0), 1) * 255).rounded()) }
            }
        case kCVPixelFormatType_OneComponent16Half:
            for y in 0..<h {
                let r = (base + y * row).assumingMemoryBound(to: UInt16.self)
                for x in 0..<w {
                    let v = float(half: r[x])
                    out[y * w + x] = v.isNaN ? 0 : UInt8((min(max(v, 0), 1) * 255).rounded())
                }
            }
        case let f: throw SubjectFinder.Failure.failed("a mask of pixel format \(f)")
        }
        return FoundPicture(width: w, height: h, bytes: out)
    }
}

/// A detector that is not there: every request `unavailable`, as on a Mac whose Vision cannot run them (gate 11's
/// path, forced for a check and for the interface's "not available on this Mac").
struct UnavailableDetector: MaskDetector {
    var why = "this Mac's Vision does not run the request"
    func subject(_ image: CGImage) async throws -> FoundPicture? { throw SubjectFinder.Failure.unavailable(why) }
    func persons(_ image: CGImage) async throws -> [FoundPicture] { throw SubjectFinder.Failure.unavailable(why) }
    func people(_ image: CGImage) async throws -> FoundPicture? { throw SubjectFinder.Failure.unavailable(why) }
}

// MARK: - 天空's clean-up

extension SubjectFinder {
    /// What is done to the detector's sky before it is a mask (the owner's pick of "A+", 2026-12-21; the comparison:
    /// side-session notes `sky-mask/天空蒙版-方案对比.md`). Measured on `plain_bund.jpg`, `plain_street.jpg`, the
    /// README's Iceland lake (`docs/readme/film-velvia-50.jpg`), the thumbs' snowfield and Yosemite, two dark interiors:
    ///
    /// 1. **Below the land, no sky** (`cutBelowBand`). Vision called the lake's mirror of the sky sky (77 % of the frame
    ///    for 56 % of sky) and a bright snowfield sky. Each lies below a band of rows, after the sky has begun, in which
    ///    (almost) no column is sky: the land. Everything below the first such band is cut. What it costs: sky seen
    ///    under a bridge deck that spans the whole frame is cut with it (the brush puts it back).
    /// 2. **Sky or nothing** (`isSky`). A dark stage answered a faint 0.58 "sky" over its floor, never ≥ 0.75; a real
    ///    sky answers 0.98–1.0. Below `leastPeak`, or covering less than `leastShare` of the frame at ½: no sky.
    /// 3. **Sure where Vision is nearly sure, edges on the photograph** (`refined`). Above the Iceland ridge Vision's
    ///    edge is on the photograph's (row 292 of 535, 201 → 3 in one row) but the 20 rows of sky over it are only
    ///    0.78–0.97 sky: a haze the sky's adjustment would fade through. So the mask is first pushed to 0 and 1 where
    ///    it is nearly so (`sure`: a smoothstep from 0.3 to 0.7; what lies between — a fog's long fade into the sky —
    ///    stays a fade, steeper), then, only where it is undecided (a band round its ½ edge), fitted to the
    ///    photograph by a colour guided filter (`guidedFilter`); the sky's inside and the land are left as `sure` made
    ///    them.
    enum Sky {
        /// The least peak a sky reaches (0.75).
        static let leastPeak: UInt8 = 191
        /// The least share of the frame a sky covers at ½.
        static let leastShare = 0.003
        /// A row is sky-free below this share of its columns at ½; a band is `bandRows` such rows running.
        static let bandShare = 0.005
        static func bandRows(_ height: Int) -> Int { max(3, height / 200) }

        /// The three steps on the detector's picture (stretched over the photograph first where its size differs); nil
        /// where no sky is left.
        static func cleaned(_ found: FoundPicture, photograph: CGImage) -> FoundPicture? {
            var p = found
            if p.width != photograph.width || p.height != photograph.height {
                p = SubjectFinder.placed(p, in: SubjectFinder.unit, width: photograph.width, height: photograph.height)
            }
            p = cutBelowBand(p).picture
            guard isSky(p) else { return nil }
            return refined(p, photograph: photograph)
        }

        /// Step 1: the rows from the first sky-free band after the sky begins cleared; `band` its first row, nil where
        /// there is none (nothing cut).
        static func cutBelowBand(_ p: FoundPicture) -> (picture: FoundPicture, band: Int?) {
            let w = p.width, h = p.height
            guard w > 0, h > 0 else { return (p, nil) }
            var share = [Double](repeating: 0, count: h)
            for y in 0..<h {
                var n = 0
                for x in 0..<w where p.bytes[y * w + x] >= 128 { n += 1 }
                share[y] = Double(n) / Double(w)
            }
            guard let top = share.firstIndex(where: { $0 > 0.02 }) else { return (p, nil) }
            let need = bandRows(h)
            var run = 0, band: Int?
            for y in top..<h {
                if share[y] < bandShare { run += 1; if run >= need { band = y - need + 1; break } } else { run = 0 }
            }
            guard let band else { return (p, nil) }
            var out = p
            for i in (band * w)..<(w * h) { out.bytes[i] = 0 }
            return (out, band)
        }

        /// Step 2: whether what is left is a sky at all.
        static func isSky(_ p: FoundPicture) -> Bool {
            guard !p.bytes.isEmpty, (p.bytes.max() ?? 0) >= leastPeak else { return false }
            let covered = p.bytes.reduce(0) { $0 + ($1 >= 128 ? 1 : 0) }
            return Double(covered) / Double(p.bytes.count) >= leastShare
        }

        /// The guided filter's window radius, in the rendition's pixels: 13 at 2048 (a long edge / 150, at least 4). A
        /// window sharpens only within its radius of an edge and smooths beyond it, so it must reach across Vision's
        /// rim: above the Iceland ridge ~1.2 % of the long edge. Compared on that ridge and the Bund's tree at / 300,
        /// / 150 and / 100, ε 10⁻³ and 10⁻⁴ (2026-12-21): / 300 left half the rim; / 150 and / 100 fitted it, the tree
        /// alike at all; ε 10⁻³ for the least noise taken from the photograph.
        static func radius(_ p: FoundPicture) -> Int { max(4, max(p.width, p.height) / 150) }
        static let epsilon = 1e-3

        /// `sure`'s smoothstep: below `sureLow` nothing, above `sureHigh` all.
        static let sureLow: Float = 0.3, sureHigh: Float = 0.7
        static func sure(_ p: FoundPicture) -> FoundPicture {
            var lut = [UInt8](repeating: 0, count: 256)
            for v in 0..<256 {
                let t = min(max((Float(v) / 255 - sureLow) / (sureHigh - sureLow), 0), 1)
                lut[v] = UInt8((t * t * (3 - 2 * t) * 255).rounded())
            }
            return FoundPicture(width: p.width, height: p.height, bytes: p.bytes.map { lut[Int($0)] })
        }

        /// Step 3: `sure`, then inside the undecided band (a box mean of radius 2r neither ~0 nor ~1) the guided
        /// filter's mask, faded in over the band's rim; elsewhere `sure`'s.
        static func refined(_ found: FoundPicture, photograph: CGImage) -> FoundPicture {
            let p = sure(found)
            let w = p.width, h = p.height, r = radius(p)
            let mean = boxMean(p, radius: 2 * r)
            guard let first = mean.firstIndex(where: { $0 > 0.01 && $0 < 0.99 }),
                  let last = mean.lastIndex(where: { $0 > 0.01 && $0 < 0.99 }),
                  let guided = guidedFilter(p, photograph: photograph, radius: r, rows: (first / w)..<(last / w + 1)) else { return p }
            var out = p
            for i in 0..<(w * h) {
                let u = mean[i]
                guard u > 0.01 && u < 0.99 else { continue }
                let t = min(u / 0.08, (1 - u) / 0.08, 1)
                let v = Float(p.bytes[i]) / 255 * (1 - t) + Float(guided[i]) / 255 * t
                out.bytes[i] = UInt8((min(max(v, 0), 1) * 255).rounded())
            }
            return out
        }

        /// He, Sun & Tang's colour guided filter of the mask, the photograph's colour (sRGB values, 0…1) its guide, at the
        /// mask's size, over `rows` (the rest the mask as it was); nil where the photograph cannot be drawn. In strips of
        /// 256 rows with a halo of 2r + 2 (the two box means' reach), so it holds ~50 MB at 2048 and not the ~200 MB of
        /// whole planes; a strip is the same as one pass over the whole (`sky_mask_selftest` D). `CIGuidedFilter` was
        /// tried first (2026-12-21) and is not this: at one size it hands the mask back untouched, and as an upsampler
        /// it scales the mask's values (255 came back 73). The box means are vImage's (`vImageSepConvolve_PlanarF`,
        /// edges extended).
        static func guidedFilter(_ p: FoundPicture, photograph: CGImage, radius r: Int, rows: Range<Int>? = nil) -> [UInt8]? {
            let w = p.width, h = p.height
            guard w > 0, h > 0, let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let data = c.data else { return nil }
            c.interpolationQuality = .high
            c.draw(photograph, in: CGRect(x: 0, y: 0, width: w, height: h))
            let rgba = data.assumingMemoryBound(to: UInt8.self)
            var out = p.bytes
            let halo = 2 * r + 2, strip = 256, rows = (rows ?? 0..<h).clamped(to: 0..<h)
            var y0 = rows.lowerBound
            while y0 < rows.upperBound {
                let y1 = min(rows.upperBound, y0 + strip), a0 = max(0, y0 - halo), a1 = min(h, y1 + halo), sh = a1 - a0, n = w * sh
                var R = [Float](repeating: 0, count: n), G = R, B = R, P = R
                for i in 0..<n {
                    let j = a0 * w + i
                    R[i] = Float(rgba[j * 4]) / 255; G[i] = Float(rgba[j * 4 + 1]) / 255; B[i] = Float(rgba[j * 4 + 2]) / 255
                    P[i] = Float(p.bytes[j]) / 255
                }
                let q = guided(R, G, B, P, width: w, height: sh, radius: r, epsilon: Float(epsilon))
                for y in y0..<y1 {
                    for x in 0..<w { out[y * w + x] = UInt8((min(max(q[(y - a0) * w + x], 0), 1) * 255).rounded()) }
                }
                y0 = y1
            }
            return out
        }

        /// The filter on one strip's planes.
        static func guided(_ R: [Float], _ G: [Float], _ B: [Float], _ P: [Float], width w: Int, height h: Int,
                           radius r: Int, epsilon eps: Float) -> [Float] {
            let n = w * h
            func box(_ a: [Float]) -> [Float] { mean(a, width: w, height: h, radius: r) }
            func mul(_ a: [Float], _ b: [Float]) -> [Float] { var o = [Float](repeating: 0, count: n); vDSP_vmul(a, 1, b, 1, &o, 1, vDSP_Length(n)); return o }
            let mR = box(R), mG = box(G), mB = box(B), mP = box(P)
            let RP = box(mul(R, P)), GP = box(mul(G, P)), BP = box(mul(B, P))
            let RR = box(mul(R, R)), RG = box(mul(R, G)), RB = box(mul(R, B)), GG = box(mul(G, G)), GB = box(mul(G, B)), BB = box(mul(B, B))
            var aR = [Float](repeating: 0, count: n), aG = aR, aB = aR, b = aR
            for i in 0..<n {
                let cR = RP[i] - mR[i] * mP[i], cG = GP[i] - mG[i] * mP[i], cB = BP[i] - mB[i] * mP[i]
                let s11 = RR[i] - mR[i] * mR[i] + eps, s12 = RG[i] - mR[i] * mG[i], s13 = RB[i] - mR[i] * mB[i]
                let s22 = GG[i] - mG[i] * mG[i] + eps, s23 = GB[i] - mG[i] * mB[i], s33 = BB[i] - mB[i] * mB[i] + eps
                // the symmetric 3 × 3's inverse by its cofactors
                let i11 = s22 * s33 - s23 * s23, i12 = s13 * s23 - s12 * s33, i13 = s12 * s23 - s13 * s22
                let i22 = s11 * s33 - s13 * s13, i23 = s13 * s12 - s11 * s23, i33 = s11 * s22 - s12 * s12
                let det = s11 * i11 + s12 * i12 + s13 * i13
                let x = (i11 * cR + i12 * cG + i13 * cB) / det, y = (i12 * cR + i22 * cG + i23 * cB) / det
                let z = (i13 * cR + i23 * cG + i33 * cB) / det
                aR[i] = x; aG[i] = y; aB[i] = z
                b[i] = mP[i] - x * mR[i] - y * mG[i] - z * mB[i]
            }
            let maR = box(aR), maG = box(aG), maB = box(aB), mb = box(b)
            var q = [Float](repeating: 0, count: n)
            for i in 0..<n { q[i] = maR[i] * R[i] + maG[i] * G[i] + maB[i] * B[i] + mb[i] }
            return q
        }

        /// A (2r + 1)² box mean, edges extended (vImage's separable convolution).
        static func mean(_ a: [Float], width w: Int, height h: Int, radius r: Int) -> [Float] {
            var src = a, dst = [Float](repeating: 0, count: a.count)
            let k = [Float](repeating: 1 / Float(2 * r + 1), count: 2 * r + 1)
            src.withUnsafeMutableBufferPointer { s in
                dst.withUnsafeMutableBufferPointer { d in
                    var bs = vImage_Buffer(data: s.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
                    var bd = vImage_Buffer(data: d.baseAddress, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: w * 4)
                    _ = vImageSepConvolve_PlanarF(&bs, &bd, nil, 0, 0, k, UInt32(k.count), k, UInt32(k.count), 0, 0,
                                                  vImage_Flags(kvImageEdgeExtend))
                }
            }
            return dst
        }

        /// The mean of a (2·radius + 1)² box round each texel, in 0…1, its window cut at the picture's edges.
        static func boxMean(_ p: FoundPicture, radius r: Int) -> [Float] {
            let w = p.width, h = p.height
            var t = [Float](repeating: 0, count: w * h), o = t
            for y in 0..<h {
                let base = y * w
                var s: Float = 0, n: Float = 0
                for x in 0...min(r, w - 1) { s += Float(p.bytes[base + x]); n += 1 }
                for x in 0..<w {
                    t[base + x] = s / n
                    if x + r + 1 < w { s += Float(p.bytes[base + x + r + 1]); n += 1 }
                    if x - r >= 0 { s -= Float(p.bytes[base + x - r]); n -= 1 }
                }
            }
            for x in 0..<w {
                var s: Float = 0, n: Float = 0
                for y in 0...min(r, h - 1) { s += t[y * w + x]; n += 1 }
                for y in 0..<h {
                    o[y * w + x] = s / n / 255
                    if y + r + 1 < h { s += t[(y + r + 1) * w + x]; n += 1 }
                    if y - r >= 0 { s -= t[(y - r) * w + x]; n -= 1 }
                }
            }
            return o
        }
    }
}
