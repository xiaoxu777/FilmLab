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

/// One scan curve for paper and single-photo progress; independent of resetting render-stage fractions.
enum FilmLabExportScan {
    static func single(at time: Double, flash: Double?, saved: Double?, tempo: Double) -> Double {
        let flash = flash ?? 0.46
        if time < flash {
            let feed = min(1, max(0, time / max(flash, 0.001)))
            return 0.05 * (1 - pow(1 - feed, 3))
        }
        return 0.05 + 0.95 * sweep(at: time, flash: flash, saved: saved, tempo: tempo, calm: false)
    }

    static func sweep(at time: Double, flash: Double?, saved: Double?, tempo: Double, calm: Bool) -> Double {
        guard !calm else { return 1 }
        guard let flash, time >= flash else { return 0 }
        let age = max(0, time - flash)
        func ease(_ x: Double) -> Double { 1 - pow(1 - min(1, max(0, x)), 3) }
        func held(_ age: Double) -> Double { 0.94 * ease(age / max(0.001, 2.8 * tempo)) }
        if let saved {
            let finish = max(saved, flash + 0.20 * tempo)
            if time < finish { return held(age) }
            let atSave = held(max(0, finish - flash))
            return atSave + (1 - atSave) * ease((time - finish) / max(0.001, 0.16 * tempo))
        }
        return held(age)
    }
}
