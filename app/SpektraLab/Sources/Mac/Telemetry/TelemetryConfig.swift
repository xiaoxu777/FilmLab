// The one place the TelemetryDeck App ID lives. While it is the placeholder, telemetry sends nothing.
// TelemetryDeck dashboard › the app › Settings shows the ID (a UUID). Paste it here, build, release.
enum TelemetryConfig {
    static let appID = "BB4B67B3-77CB-45E8-A098-EC0F53CDA886"

    /// TelemetryDeck's ingest endpoint (Ingest API v2: an array of signals, no namespace needed).
    static let endpoint = "https://nom.telemetrydeck.com/v2/"

    static var configured: Bool { !appID.isEmpty && appID != "REPLACE_WITH_APP_ID" }
}
