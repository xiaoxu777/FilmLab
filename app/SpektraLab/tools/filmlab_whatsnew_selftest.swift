//  filmlab_whatsnew_selftest.swift — compile with FilmLabWhatsNewDecision.swift; no app or defaults.

@main
enum FilmLabWhatsNewSelftest {
    static func main() {
        typealias Decision = FilmLabWhatsNewDecision
        let cases: [(String, String?, Bool, Bool, Decision)] = [
            ("2.7.1", nil, false, true, .recordSilently),
            ("2.8.0", nil, false, false, .recordSilently),
            ("2.7.1", nil, true, true, .show),
            ("2.7.1", "2.7.0", true, true, .show),
            ("2.7.1", "2.7.1", true, true, .none),
            ("2.7.1", "2.8.0", true, true, .none),
            ("2.8.0", "2.7.1", true, false, .none),
            ("2.8.0", nil, true, false, .none),
            ("2.10.0", "2.9.1", true, true, .show),
            ("2.7.0", "2.7", true, true, .none),
            ("2.7.1", "2.7.0", false, true, .show),
        ]
        for (running, seen, welcomed, hasEntry, expected) in cases {
            let result = Decision.atLaunch(running: running, seen: seen, welcomed: welcomed, hasEntry: hasEntry)
            precondition(result == expected, "Unexpected decision for \(running), seen \(seen ?? "nil"), welcomed \(welcomed), entry \(hasEntry)")
        }

        let entry = FilmLabReleaseNote(version: "2.7.1", date: "2026-12-02",
                                       notes: ["en": ["English"], "zh-Hans": ["简体"], "ja": ["日本語"]])
        precondition(entry.lines(in: "ja") == ["日本語"])
        precondition(entry.lines(in: "zh-Hant") == ["简体"])
        precondition(entry.lines(in: "fr") == ["English"])
        let chineseOnly = FilmLabReleaseNote(version: "2.7.1", date: "2026-12-02", notes: ["zh-Hans": ["简体"]])
        precondition(chineseOnly.lines(in: "ja") == ["简体"])
        print("11 launch decisions and 4 language lookups passed")
    }
}
