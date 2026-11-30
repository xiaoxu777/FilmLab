// Wall-clock completion intervals include the exporter's concurrency. This observer never schedules work.
import Foundation

struct FilmLabExportProgress {
    private(set) var seconds: Double?
    private(set) var average: Double?
    private var began = Date.now
    private var lastCompletion: Date?
    private var lastUpdate = Date.distantPast

    mutating func begin(at date: Date) { self = Self(); began = date }

    mutating func completion(at date: Date) {
        let interval = max(0.02, date.timeIntervalSince(lastCompletion ?? began))
        average = average.map { 0.75 * $0 + 0.25 * interval } ?? interval
        lastCompletion = max(lastCompletion ?? began, date)
    }

    mutating func update(at date: Date, total: Int, completed: Int) {
        guard date.timeIntervalSince(lastUpdate) >= 1 else { return }
        lastUpdate = date
        guard total > 1, let average else { seconds = nil; return }
        guard completed < total else { seconds = 0; return }
        let age = date.timeIntervalSince(lastCompletion ?? began)
        let stalled = age > max(8, 3 * average)
        let raw = max(Double(total - completed) * average, stalled ? age * 1.2 : 0)
        // Normal samples can raise the displayed estimate by at most 20% per second. A genuine
        // stall may revise it more: claiming an ever shrinking ETA while work is stuck is misleading.
        seconds = seconds.map { stalled ? raw : min(raw, max(1, $0) * 1.2) } ?? raw
    }

    enum Unit { case seconds, minutes, hours }
    static func rounded(_ seconds: Double) -> (Int, Unit) {
        if seconds < 10 { return (max(1, Int(ceil(seconds))), .seconds) }
        if seconds < 60 { return (max(10, Int((seconds / 5).rounded()) * 5), .seconds) }
        if seconds < 3600 { return (max(1, Int((seconds / 60).rounded())), .minutes) }
        return (max(1, Int((seconds / 3600).rounded())), .hours)
    }
}

/// Design seconds: lift → negative projection → cone out → develop → lift/file.
/// The first fast-file cycle is 0.42 + 0.50 + 0.15 + 0.60 + 0.22 = 1.89 s.
/// File work owns its own clock; a slow file holds the image low rather than holding the exporter.
enum FilmLabExportBeat {
    static let lift = 0.32
    static let negative = 0.10
    static let firstProjectionAt = lift + negative
    static let laterNegative = 0.10
    static let firstProjection = 0.50
    static let batchProjection = 0.20
    static let coneOut = 0.15
    static let develop = 0.60
    static let settle = 0.18
    static let file = 0.22
    static let flights = 2
    static let gather = 0.30
    static let endHold = 1.2
    static let dimOut = 0.4
    static let home = 0.45
    static let failed = 0.56
}

/// Positive density, after the projection and the cone's fade. The first layer reveals shadows;
/// a saved file lets the normal colour layer finish. A file still being made stays below 0.38.
enum FilmLabExportDevelop {
    static func start(projection: Double, duration: Double, tempo k: Double) -> Double {
        projection + (duration + FilmLabExportBeat.coneOut) * k
    }

    static func amount(at time: Double, projection: Double?, duration: Double,
                       saved: Double?, off: Double?, tempo k: Double) -> Double {
        guard let projection else { return 0 }
        let start = self.start(projection: projection, duration: duration, tempo: k)
        let lowEnd = start + FilmLabExportBeat.develop * 0.5 * k
        func ease(_ x: Double) -> Double { 1 - pow(1 - min(1, max(0, x)), 3) }
        func held(_ t: Double) -> Double {
            if t <= lowEnd { return 0.32 * ease((t - start) / max(0.001, lowEnd - start)) }
            return 0.32 + 0.06 * (1 - exp(-(t - lowEnd) / 2.5))
        }
        guard let saved else { return held(time) }
        let from = max(saved, lowEnd)
        let to = max(off ?? self.off(projection: projection, duration: duration, saved: saved, tempo: k), from + 0.001)
        if time <= from { return held(time) }
        let a = held(from)
        return a + (1 - a) * ease((time - from) / (to - from))
    }

    static func off(projection: Double, duration: Double, saved: Double, tempo k: Double) -> Double {
        max(start(projection: projection, duration: duration, tempo: k) + FilmLabExportBeat.develop * k,
            saved + FilmLabExportBeat.settle * k)
    }
}
