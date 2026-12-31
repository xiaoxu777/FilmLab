// kept_setting_selftest.swift — `@KeptSetting` (Sources/DesignSystem/KeptSetting.swift): a view's setting in the
// defaults that re-runs its view when ITS key changes and by nothing else (the owner, 2026-12-26: 导出's switches and
// sections 「卡卡的不跟手」; every write to the defaults was a pass over the whole window, because `@AppStorage` cannot
// observe a key with a dot in it and listens to the whole store instead).
//
//   swiftc -O -parse-as-library -D KEPT_SETTING_SELFTEST -o kept_setting_selftest \
//       Sources/DesignSystem/KeptSetting.swift tools/kept_setting_selftest.swift
import Foundation
import Observation
import SwiftUI

@main
struct KeptSettingSelfTest {
    static var passed = 0, failed: [String] = []
    static func expect(_ ok: Bool, _ what: String) { if ok { passed += 1 } else { failed.append(what) } }

    /// Whether reading `read` is said to have changed while `act` runs: what re-runs a view that read it.
    static func told(_ read: () -> Void, by act: () -> Void) -> Bool {
        let flag = Flag()
        withObservationTracking(read) { flag.set() }
        act()
        return flag.value
    }
    final class Flag: @unchecked Sendable {
        private let lock = NSLock(); private var on = false
        func set() { lock.lock(); on = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return on }
    }

    /// One run of every check on a suite of its own (trap 24): the names of those that failed.
    static func run() -> [String] {
        failed = []
        let name = "spk.kept-setting-selftest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let store = KeptSettings(defaults)

        @KeptSetting("filmlab.export.fold.creditMark", store: store) var folded = true
        @KeptSetting("filmlab.export.fold.creditMark", store: store) var foldedElsewhere = false
        @KeptSetting("ui.scale", store: store) var scale = 100
        @KeptSetting("ui.appearance", store: store) var appearance = "dark"

        // An absent key is each declaration's own default, as `@AppStorage`'s is; nothing is written by reading.
        expect(folded == true && foldedElsewhere == false, "an absent key reads as each declaration's own default")
        expect(scale == 100 && appearance == "dark", "an absent Int and String read as their defaults")
        expect(defaults.object(forKey: "ui.scale") == nil, "reading writes nothing to the defaults")

        // A write through the wrapper is in the defaults, and every holder of the key has it.
        folded = false
        expect(defaults.object(forKey: "filmlab.export.fold.creditMark") as? Bool == false, "a write through the wrapper is in the defaults")
        expect(foldedElsewhere == false && folded == false, "another holder of the key reads the written value")
        folded = true
        expect(foldedElsewhere == true, "…and follows it when it changes")
        let binding = $scale
        binding.wrappedValue = 120
        expect(scale == 120 && defaults.integer(forKey: "ui.scale") == 120, "the `$` binding writes the same value")

        // THE RULE: a view that read one key is not re-run by a write to another — through a wrapper or straight to the store.
        expect(!told({ _ = scale }, by: { folded = false }), "a holder of ui.scale is not told of a fold's write through its wrapper")
        expect(!told({ _ = scale }, by: { defaults.set(Data([1, 2, 3]), forKey: "filmlab.export.frameBorder") }),
               "a holder of ui.scale is not told of another key written straight to the defaults")
        expect(!told({ _ = scale; _ = appearance }, by: { defaults.set(true, forKey: "filmlab.export.creditMark.enabled") }),
               "…nor a holder of two keys, of a third")
        expect(store.rereadCount > 0, "the store's note did re-read the boxes (the test above saw a real re-read)")
        // …and is re-run by a write to its own, whoever makes it.
        expect(told({ _ = scale }, by: { scale = 150 }), "a holder is told of its own key's write through a wrapper")
        expect(told({ _ = scale }, by: { defaults.set(80, forKey: "ui.scale") }) && scale == 80,
               "a holder is told of its own key written straight to the defaults, and reads the new value in the same turn")
        expect(!told({ _ = scale }, by: { defaults.set(80, forKey: "ui.scale") }), "the same value written again tells nobody")
        expect(!told({ _ = scale }, by: { scale = 80 }), "…through the wrapper too")
        expect(told({ _ = appearance }, by: { defaults.removeObject(forKey: "ui.appearance"); defaults.set("light", forKey: "ui.appearance") })
               && appearance == "light", "a String key written straight to the defaults is read")
        expect(told({ _ = scale }, by: { defaults.removeObject(forKey: "ui.scale") }) && scale == 100,
               "a key removed is the declaration's default again")

        // A launch argument's value (`-key YES`, `-key 120`: strings in the argument domain) is read as the defaults read it.
        defaults.set("YES", forKey: "filmlab.showAdvanced")
        defaults.set("120", forKey: "ui.scale.argument")
        @KeptSetting("filmlab.showAdvanced", store: store) var advanced = false
        @KeptSetting("ui.scale.argument", store: store) var argued = 100
        expect(advanced == true, "an argument's \"YES\" is true")
        expect(argued == 120, "an argument's \"120\" is 120")
        return failed
    }

    static func main() {
        let plain = run()
        for what in plain { print("  FAIL  \(what)") }
        let green = passed
        // Each broken rule must turn a check red.
        var brokenRed = 0
        for (rule, names) in [(KeptSettings.Broken.saysEveryReread, "a box that says so at every re-read (what a dotted @AppStorage key did)"),
                              (.deafToTheStore, "a store that never hears a write made straight to the defaults")] {
            KeptSettings.broken = rule
            let red = run()
            KeptSettings.broken = nil
            if red.isEmpty { print("  FAIL  broken rule not caught: \(names)") } else { brokenRed += 1 }
        }
        let ok = plain.isEmpty && brokenRed == 2
        print("kept setting: \(green - plain.count) passed, \(plain.count) failed; \(brokenRed) of 2 broken rules turn it red")
        exit(ok ? 0 : 1)
    }
}
