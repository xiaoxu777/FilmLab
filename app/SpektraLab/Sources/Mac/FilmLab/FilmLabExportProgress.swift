// Wall-clock completion intervals include the exporter's concurrency. This observer never schedules work.
import Foundation

struct FilmLabExportProgress {
    private(set) var seconds: Double?
    private(set) var average: Double?
    private var intervals = 0
    private var lastCompletion: Date?
    private var lastUpdate = Date.distantPast

    mutating func completion(at date: Date) {
        // The first completion is the origin. Its decode and engine warm-up price no other photo.
        guard let previous = lastCompletion else { lastCompletion = date; return }
        let interval = date.timeIntervalSince(previous)
        guard interval > 0 else { return }
        intervals += 1
        let weight = intervals == 2 ? 0.5 : 0.25
        average = average.map { (1 - weight) * $0 + weight * interval } ?? interval
        lastCompletion = date
    }

    mutating func update(at date: Date, total: Int, completed: Int) {
        guard date.timeIntervalSince(lastUpdate) >= 1 else { return }
        lastUpdate = date
        guard total > 1, intervals >= 2, let lastCompletion, let average else { seconds = nil; return }
        guard completed < total else { seconds = 0; return }
        let age = date.timeIntervalSince(lastCompletion)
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

enum FilmLabExportBeat {
    static let ramp = 0.70
    /// The room is dark first (dim about 60 %), then the group comes in; nothing is filed before it has settled.
    static let groupIn = 0.40
    static let settled = 0.88
    static let clear = 0.30
    static let lift = 0.14
    static let travel = 0.72
    static let approach = 0.53
    static let mouth = lift + approach
    static let flapOpen = 0.16
    static let spacing = 0.40
    static let fade = 0.30
    static let hold = 3.0
    static let home = 0.45
    /// The enlarger's lamp: it comes on as the group settles, and no sheet leaves before it has been seen lit
    /// (`exposed`: a single print saved before the room was dark used to leave at `settled`, the very frame the
    /// apparatus reached full opacity and began its end ramp, so the light never showed at all).
    static let lampOn = 0.62
    static let lampRamp = 0.42
    static let exposed = lampOn + lampRamp + 0.20
    /// How far the lamp goes down while a finished sheet leaves, and for how much of that sheet's flight.
    static let lampDip = 0.62

    /// The lamp while a sheet that left `age` seconds ago is on its way (`duration`: its whole flight): down as it
    /// lifts, low while it clears the stack, up again on the sheet under it before the flight is forgotten. 0…1.
    static func lampAway(_ age: Double, of duration: Double) -> Double {
        guard duration > 0, age >= 0 else { return 0 }
        let x = age / duration
        return ease(x, 0.19) * (1 - ease(x - 0.36, 0.56))
    }

    static func unit(_ age: Double, _ duration: Double) -> Double { min(1, max(0, age / duration)) }
    static func ease(_ age: Double, _ duration: Double) -> Double {
        let x = unit(age, duration)
        return x * x * (3 - 2 * x)
    }
    // Unit step of an underdamped second-order spring, with zero initial velocity.
    static func spring(_ age: Double, response: Double, damping: Double) -> Double {
        let w = 2 * Double.pi / response, d = sqrt(1 - damping * damping)
        let t = max(0, age) * w
        return 1 - exp(-damping * t) * (cos(d * t) + damping / d * sin(d * t))
    }
}
