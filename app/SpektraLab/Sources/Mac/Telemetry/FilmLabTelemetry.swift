// Anonymous usage counts, sent to TelemetryDeck (Ingest API v2) with a plain URLSession POST — no SDK.
//
// What is sent: a signal's name, a few words about it (an app version, a stock's name, an export format, a
// count), the app version and build, the macOS version, the language, and a random ID made on this Mac
// (hashed before it leaves). Never a file name, a path, a picture, a user name or a greeting's name.
//
// It sends nothing when: the App ID is the placeholder (TelemetryConfig), the Settings switch is off, or the
// launch is a check's (any `--` argument). A Debug build or a check copy sends in TelemetryDeck's test mode.
import CryptoKit
import Foundation
import UIKit

enum FilmLabTelemetry {
    // Signal names, one place. TelemetryDeck's convention: scopes capitalised, the event lowercase.
    enum Signal: String {
        case launched = "App.launched"
        case updateInstalled = "App.updateInstalled"
        case photosImported = "Library.photosImported"
        case stockApplied = "Film.stockApplied"
        case exportDone = "Export.done"
    }

    static let enabledKey = "filmlab.telemetry.enabled"
    private static let userKey = "filmlab.telemetry.user"
    private static let lastBuildKey = "filmlab.telemetry.lastBuild"

    /// The Settings switch. On unless turned off.
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    private static let isCheckLaunch = CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }
    private static let isCheckCopy = Bundle.main.bundleIdentifier?.contains(".check.") == true
    private static var testMode: Bool {
        #if DEBUG
        return true
        #else
        return isCheckCopy
        #endif
    }

    private static var active: Bool { TelemetryConfig.configured && enabled && !isCheckLaunch }

    /// A launch: `App.launched`, and `App.updateInstalled` when the build differs from the last launch's.
    static func launched() {
        let build = info("CFBundleVersion"), version = info("CFBundleShortVersionString")
        let last = UserDefaults.standard.string(forKey: lastBuildKey)
        if !isCheckLaunch { UserDefaults.standard.set(build, forKey: lastBuildKey) }
        send(.launched)
        if let last, last != build { send(.updateInstalled, ["fromBuild": last, "toVersion": version]) }
    }

    /// One signal. `parameters` must hold only plain words and counts — never names of files or people.
    static func send(_ signal: Signal, _ parameters: [String: String] = [:]) {
        guard active else { return }
        var payload = defaults
        for (k, v) in parameters { payload["FilmLab.\(k)"] = v }
        let body: [[String: Any]] = [[
            "appID": TelemetryConfig.appID,
            "clientUser": user,
            "sessionID": session,
            "type": signal.rawValue,
            "isTestMode": testMode,
            "receivedAt": ISO8601DateFormatter().string(from: Date()),
            "payload": payload,
        ]]
        guard let url = URL(string: TelemetryConfig.endpoint),
              let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        request.timeoutInterval = 15
        URLSession.shared.dataTask(with: request) { _, _, _ in }.resume()   // best effort: a failure is dropped
    }

    // MARK: - The pieces every signal carries

    private static let session = UUID().uuidString

    /// A random ID made once on this Mac, sent only as its SHA-256 (TelemetryDeck salts and hashes it again).
    private static let user: String = {
        let d = UserDefaults.standard
        let raw: String
        if let kept = d.string(forKey: userKey) { raw = kept } else { raw = UUID().uuidString; d.set(raw, forKey: userKey) }
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }()

    private static let defaults: [String: String] = {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let version = info("CFBundleShortVersionString"), build = info("CFBundleVersion")
        return [
            "TelemetryDeck.AppInfo.version": version,
            "TelemetryDeck.AppInfo.buildNumber": build,
            "TelemetryDeck.AppInfo.versionAndBuildNumber": "\(version) \(build)",
            "TelemetryDeck.Device.operatingSystem": "macOS",
            "TelemetryDeck.Device.platform": "macOS",
            "TelemetryDeck.Device.systemVersion": "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "TelemetryDeck.Device.systemMajorVersion": "\(os.majorVersion)",
            "TelemetryDeck.Device.systemMajorMinorVersion": "\(os.majorVersion).\(os.minorVersion)",
            "TelemetryDeck.Device.architecture": architecture,
            "TelemetryDeck.RunContext.locale": Locale.current.identifier,
            "TelemetryDeck.RunContext.language": Locale.preferredLanguages.first ?? "",
            "TelemetryDeck.SDK.name": "FilmLab-URLSession",
        ]
    }()

    private static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    private static func info(_ key: String) -> String { Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "" }
}
