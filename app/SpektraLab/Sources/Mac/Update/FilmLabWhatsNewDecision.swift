//  FilmLabWhatsNewDecision.swift — the launch decision, independent of the window and UserDefaults.

import Foundation

enum FilmLabWhatsNewDecision: Equatable {
    case none, recordSilently, show

    static func atLaunch(running: String, seen: String?, welcomed: Bool, hasEntry: Bool) -> Self {
        if seen == nil && !welcomed { return .recordSilently }
        guard hasEntry else { return .none }
        guard let seen else { return .show }

        // The release tool accepts both major.minor and major.minor.patch.
        let count = max(running.split(separator: ".").count, seen.split(separator: ".").count)
        func padded(_ version: String) -> String {
            version + String(repeating: ".0", count: count - version.split(separator: ".").count)
        }
        return padded(running).compare(padded(seen), options: .numeric) == .orderedDescending ? .show : .none
    }
}

struct FilmLabReleaseNote: Decodable, Equatable, Identifiable {
    let version: String
    let date: String
    let notes: [String: [String]]

    var id: String { version }

    /// Traditional Chinese reads Simplified before English; every other language reads English first.
    func lines(in language: String) -> [String] {
        let fallbacks = language == "zh-Hant" ? ["zh-Hans", "en"] : ["en", "zh-Hans"]
        for code in [language] + fallbacks {
            if let lines = notes[code], !lines.isEmpty { return lines }
        }
        return []
    }
}
