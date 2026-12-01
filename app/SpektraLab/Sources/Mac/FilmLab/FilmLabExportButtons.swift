import SwiftUI
import UIKit

enum FilmLabExportAction: String {
    case stop, collapse, done, reveal, esc

    static var scripted: (Double, Self)? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--filmlab-export-press"), i + 1 < args.count else { return nil }
        let pair = args[i + 1].split(separator: ":")
        guard pair.count == 2, let s = Double(pair[0]), s.isFinite, s >= 0,
              let action = Self(rawValue: String(pair[1])) else { return nil }
        return (s, action)
    }

    @MainActor static func canHandleEscape(in router: AppRouter) -> Bool {
        guard let window = FilmLabExportStage.shared.curtainSurface?.window else { return false }
        return window.isKeyWindow && window.rootViewController?.presentedViewController == nil
            && router.cover == nil && router.sheets.isEmpty && !MacLibraryBrowser.shared.modal
            && !MacShortcutRegistry.shared.typing && !MacAppKitEdit.owns
    }

    @MainActor @discardableResult
    func perform(_ show: FilmLabExportShow, router: AppRouter, scripted: Bool = false) -> Bool {
        guard show.up else { return false }
        let ended = show.endAt != nil
        switch self {
        case .esc where Self.canHandleEscape(in: router):
            return (ended ? Self.done : .collapse).perform(show, router: router)
        case .collapse where !ended: show.collapse()
        case .done where ended: show.dismissEnd()
        case .stop where show.running && !show.stopped:
            if show.demo { FilmLabExportCheck.stop() }
            else { show.requestStop(); MacExportRun.shared.stop() }
        case .reveal where ended:
            guard let url = show.folder else { return false }
            if scripted || show.demo {
                FileHandle.standardError.write(Data("EXPORT-PRESS would reveal \(url.absoluteString)\n".utf8))
            } else { UIApplication.shared.open(url) }
        default: return false
        }
        return true
    }
}

struct FilmLabExportButtons: View {
    @Environment(AppServices.self) private var model
    let show: FilmLabExportShow
    let units: FilmLabExportWindowUnits
    let resultOpacity: Double
    var body: some View {
        let ended = show.endAt != nil
        ZStack {
            HStack(spacing: units.pt(12)) {
                button(.stop, L("Stop Export"), "stop.fill")
                    .opacity(show.stopped ? 0.45 : 1).disabled(show.stopped || !show.running)
                button(.collapse, L("Collapse"), "chevron.down")
            }
            .opacity(1 - resultOpacity).disabled(ended).allowsHitTesting(!ended).accessibilityHidden(ended)
            HStack(spacing: units.pt(12)) {
                if show.written > 0 && show.folder != nil { button(.reveal, L("Show in Finder"), "folder") }
                button(.done, L("Done"), nil)
            }
            .opacity(resultOpacity).disabled(!ended).allowsHitTesting(ended).accessibilityHidden(!ended)
        }
        .onDisappear { show.clearHover() }
    }

    private func button(_ action: FilmLabExportAction, _ title: String, _ symbol: String?) -> some View {
        Button { action.perform(show, router: model.router) } label: {
            HStack(spacing: units.pt(7)) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .font(units.font(15, .medium)).fixedSize()
        }
        .buttonStyle(FilmLabExportButtonStyle(amber: action == .reveal, equalWidth: action == .reveal || action == .done, units: units))
        .onHover { show.hover($0, over: action) }
        .accessibilityLabel(title)
        .accessibilityIdentifier(action == .collapse ? "filmlab.export.collapse" : "filmlab.export.curtain." + action.rawValue)
    }
}

private struct FilmLabExportButtonStyle: ButtonStyle {
    let amber: Bool
    let equalWidth: Bool
    let units: FilmLabExportWindowUnits
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(amber ? Theme.onSelection : Theme.text)
            .padding(.horizontal, units.pt(14)).frame(width: equalWidth ? units.pt(156) : nil, height: units.pt(36))
            .background {
                RoundedRectangle(cornerRadius: units.pt(8), style: .continuous)
                    .fill(amber ? Theme.accent : Theme.card).brightness(hovered ? 0.055 : 0)
            }
            .contentShape(Rectangle()).scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.24, dampingFraction: 0.82), value: configuration.isPressed)
            .onHover { hovered = $0 }
    }
}
