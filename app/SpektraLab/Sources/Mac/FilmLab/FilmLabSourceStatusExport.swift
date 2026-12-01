import SwiftUI

@MainActor
struct FilmLabSourceExportPlan {
    static func unavailable(_ frame: LibraryFrame, requireFullSize: Bool = false, find: (UUID) -> LibraryFrame?) -> Bool {
        let status = FilmLabSourceStatus.shared
        func blocked(_ frame: LibraryFrame) -> Bool {
            guard let url = frame.picture.fileURL else { return false }
            return status.isOffline(url) || (requireFullSize && !frame.original.isAvailable && status.isTracked(url))
        }
        let parts = frame.double?.frameIDs ?? [frame.pair?.left?.frame, frame.pair?.right?.frame].compactMap { $0 }
        return blocked(frame) || parts.compactMap(find).contains(where: blocked)
    }

    struct Request {
        var id: UUID?
        var url: URL?
        var source: UUID?
    }
    let connectedIDs: [UUID]
    let offlineCount: Int
    let requestedCount: Int
    let source: UUID?
    var allOffline: Bool { offlineCount > 0 && offlineCount == requestedCount }

    init(requested: [Request], library: FrameCatalog? = nil) {
        let status = FilmLabSourceStatus.shared
        let catalog = library ?? status.library
        var ids: [UUID] = [], skipped = 0, firstSource: UUID?
        for request in requested {
            let frame = catalog?.frame(request.id)
            if status.isOffline(request.url) || frame.map({ Self.unavailable($0) { catalog?.frame($0) } }) == true {
                skipped += 1
                if firstSource == nil { firstSource = request.source }
            } else if let id = request.id { ids.append(id) }
        }
        connectedIDs = ids
        offlineCount = skipped
        requestedCount = requested.count
        source = firstSource
    }
    init(requested rows: [MacImage], library: FrameCatalog? = nil) {
        self.init(requested: rows.map { Request(id: $0.develop?.frameID, url: $0.url, source: $0.id.source) }, library: library)
    }
    init(requested ids: [UUID], library: FrameCatalog? = nil) {
        self.init(requested: ids.map { Request(id: $0, url: nil) }, library: library)
    }
    private static let logsPlans = CommandLine.arguments.contains("--filmlab-source-export-log")
    private static var lastLog: String?
    func log() {
        if Self.logsPlans {
            let line = "source-export requested=\(requestedCount) offline=\(offlineCount) connected=\(connectedIDs.map(\.uuidString).joined(separator: ","))"
            if Self.lastLog != line { print(line); Self.lastLog = line }
        }
    }
}

struct FilmLabSourceExportControls<Content: View>: View {
    let plan: FilmLabSourceExportPlan
    let height: CGFloat
    @ViewBuilder let button: () -> Content

    init(_ plan: FilmLabSourceExportPlan, height: CGFloat = 40, @ViewBuilder button: @escaping () -> Content) {
        self.plan = plan
        self.height = height
        self.button = button
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                button()
                    .disabled(plan.allOffline)
                    .accessibilityHidden(plan.allOffline)
                    .opacity(plan.allOffline ? 0 : 1)
                    .overlay {
                        if plan.allOffline {
                            Button(L("Data source disconnected")) {}
                                .buttonStyle(.plain).disabled(true)
                                .font(Theme.Font.ui(14, .semibold)).foregroundStyle(Theme.dim)
                                .frame(maxWidth: .infinity).frame(height: height)
                                .background(Theme.card, in: RoundedRectangle(cornerRadius: 9))
                        }
                    }
                if plan.allOffline { FilmLabReconnectButton(source: plan.source) }
            }
            if plan.offlineCount > 0 && !plan.allOffline {
                Text(L("\(plan.offlineCount) disconnected, skipped during export"))
                    .font(Theme.Font.ui(12)).foregroundStyle(Theme.secondaryText)
            }
        }
    }
}
