//  KeptSetting.swift — a view's own setting in the defaults, read without listening to the whole store.
//
//  `@AppStorage` cannot key-value observe a key with a dot in it — "ui.scale", every "filmlab.…" fold — so for those
//  SwiftUI listens for the store's any-change note, and **every write of any key re-runs every view that holds one**.
//  The window's root, its layout and its bar held `ui.scale` (`RootView`, `MainWindowLayout`, `WindowToolbar`), so a
//  switch flipped or a section unfolded in 导出 — each a write to the defaults — was a pass over the whole window
//  before its own animation could draw a frame: 45-75 ms of the main thread at the press, 130-160 where the canvas
//  gained a plate too, in 2.8.3 as in the build after it (FilmLab, 2026-12-26, the owner: 「展开的时候都没有丝滑的动画
//  了，而且其他功能开关也都变得有点卡卡的不跟手」; the last performance pass's note 5 named the cause and left it).
//
//  `@KeptSetting` is the same thing to the view that holds it — a value kept under a key, a binding by `$`, the
//  declaration's own default while the key is absent, an argument's `-key value` read as the defaults read it — with one
//  difference: a view is re-run when **its** key's value changes, and by nothing else. One box a key (`KeptSettings`),
//  observed by the views that read it (Observation); the store's any-change note only re-reads the boxes, and a box
//  whose value is as it was says nothing. A write from outside the wrapper (`UserDefaults.standard.set`, a check's
//  hook, Settings) is seen the same way, in the same turn.
//
//  `tools/kept_setting_selftest.swift` holds it to that.

import Foundation
import Observation
import SwiftUI

/// One key's value as the defaults hold it: nil while the key is absent.
@Observable
final class KeptSettingBox<Value: Equatable>: @unchecked Sendable {
    var value: Value?
    init(_ value: Value?) { self.value = value }
    #if KEPT_SETTING_SELFTEST
    /// The self-test's broken rule: the value said to have changed where it has not.
    func say() { withMutation(keyPath: \.value) {} }
    #endif
}

/// The boxes, one a key, and the one listener that re-reads them when the store says something changed.
final class KeptSettings: @unchecked Sendable {
    static let shared = KeptSettings(.standard)

    let defaults: UserDefaults
    private let lock = NSLock()
    private var boxes: [String: AnyObject] = [:]
    private var rereads: [String: @Sendable () -> Void] = [:]
    private var watch: NSObjectProtocol?
    /// Times the store's note re-read the boxes, for a check to read.
    private(set) var rereadCount = 0

    init(_ defaults: UserDefaults) { self.defaults = defaults }

    #if KEPT_SETTING_SELFTEST
    /// The self-test's broken rules: each must turn a check red.
    enum Broken { case saysEveryReread, deafToTheStore }
    nonisolated(unsafe) static var broken: Broken?
    #endif
    deinit { if let watch { NotificationCenter.default.removeObserver(watch) } }

    /// `key`'s box, made at its first asking with the value the defaults hold now.
    func box<Value: Equatable>(_ key: String, read: @escaping @Sendable (UserDefaults, String) -> Value?) -> KeptSettingBox<Value> {
        lock.lock(); defer { lock.unlock() }
        if let kept = boxes[key] as? KeptSettingBox<Value> { return kept }
        // (`UserDefaults` is safe to read from any thread; the re-read runs on the main one.)
        nonisolated(unsafe) let defaults = defaults
        let box = KeptSettingBox<Value>(read(defaults, key))
        boxes[key] = box
        rereads[key] = { [weak box] in
            guard let box else { return }
            let now = read(defaults, key)
            #if KEPT_SETTING_SELFTEST
            if KeptSettings.broken == .saysEveryReread { box.value = now; box.say(); return }
            #endif
            // Said only when it is another value: a box as it was re-runs nobody.
            if box.value != now { box.value = now }
        }
        if watch == nil {
            watch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { [weak self] _ in
                // The note comes on the thread that wrote. The boxes are the views': changed on the main thread alone.
                if Thread.isMainThread { self?.reread() } else { DispatchQueue.main.async { self?.reread() } }
            }
        }
        return box
    }

    /// Every box against the defaults as they are now.
    func reread() {
        #if KEPT_SETTING_SELFTEST
        if KeptSettings.broken == .deafToTheStore { return }
        #endif
        lock.lock()
        let all = Array(rereads.values)
        rereadCount += 1
        lock.unlock()
        for one in all { one() }
    }
}

/// A view's setting kept under `key` in the defaults (see the head of the file): `@AppStorage`'s shape, re-running
/// its view only when this key's value changes.
@propertyWrapper
struct KeptSetting<Value: Equatable>: DynamicProperty {
    private let key: String
    private let fallback: Value
    private let box: KeptSettingBox<Value>
    private let write: (UserDefaults, String, Value) -> Void
    private let store: KeptSettings

    fileprivate init(_ key: String, fallback: Value, store: KeptSettings,
                     read: @escaping @Sendable (UserDefaults, String) -> Value?, write: @escaping (UserDefaults, String, Value) -> Void) {
        self.key = key; self.fallback = fallback; self.store = store; self.write = write
        box = store.box(key, read: read)
    }

    var wrappedValue: Value {
        get { box.value ?? fallback }
        nonmutating set {
            guard box.value != newValue else { return }
            box.value = newValue
            write(store.defaults, key, newValue)
        }
    }

    var projectedValue: Binding<Value> {
        Binding(get: { wrappedValue }, set: { wrappedValue = $0 })
    }
}

extension KeptSetting where Value == Bool {
    init(wrappedValue: Bool, _ key: String, store: KeptSettings = .shared) {
        // `bool(forKey:)` reads an argument's "YES" as the defaults do; an absent key is the declaration's default.
        self.init(key, fallback: wrappedValue, store: store,
                  read: { $0.object(forKey: $1) == nil ? nil : $0.bool(forKey: $1) }, write: { $0.set($2, forKey: $1) })
    }
}

extension KeptSetting where Value == Int {
    init(wrappedValue: Int, _ key: String, store: KeptSettings = .shared) {
        self.init(key, fallback: wrappedValue, store: store,
                  read: { $0.object(forKey: $1) == nil ? nil : $0.integer(forKey: $1) }, write: { $0.set($2, forKey: $1) })
    }
}

extension KeptSetting where Value == String {
    init(wrappedValue: String, _ key: String, store: KeptSettings = .shared) {
        self.init(key, fallback: wrappedValue, store: store, read: { $0.string(forKey: $1) }, write: { $0.set($2, forKey: $1) })
    }
}
