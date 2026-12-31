import SwiftUI
import UIKit

struct FilmLabExportCreditSection: View {
    private enum Field { case name, copyright }
    @KeptSetting(FilmLabExportCredit.enabledKey) private var enabled = false
    @KeptSetting(FilmLabExportCredit.nameKey) private var name = ""
    @KeptSetting(FilmLabExportCredit.copyrightKey) private var copyright = ""
    @KeptSetting("filmlab.export.fold.credit") private var folded = false
    @FocusState private var focus: Field?
    private let checkScroll = CommandLine.arguments.contains("--filmlab-export-credit-scroll")

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FilmLabSectionHeader(title: L("Photo credit"), folded: folded && !checkScroll, id: "export.credit") { folded.toggle() }
            FilmLabFold(open: !folded || checkScroll) {
                VStack(alignment: .leading, spacing: 8) {
                    // The column's own switch, and the whole row its button, as the other sections' are (`View.switchRow`).
                    HStack(spacing: 8) {
                        Text(L("Write photo information"))
                        Spacer(minLength: 8)
                        FilmLabExportSwitch(label: L("Write photo information"), isOn: $enabled)
                            .accessibilityIdentifier("filmlab.export.credit.enabled")
                    }
                    .frame(minHeight: 30)
                    .switchRow($enabled)
                    if enabled {
                        field(.name, L("Photographer"), text: $name, placeholder: "")
                        field(.copyright, L("Copyright"), text: $copyright,
                              placeholder: FilmLabExportCredit.suggestion(for: name) ?? "")
                        Text(L("Leave copyright blank to use the suggested notice."))
                            .font(Theme.Font.ui(11.5)).foregroundStyle(Theme.dim)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .font(Theme.Font.ui(13, .medium))
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .filmLabFoldAnimation(value: folded && !checkScroll)
        .onChange(of: focus) { _, _ in MacShortcutRegistry.shared.typingMayHaveChanged() }
        .onChange(of: MacKeyFocus.shared.pulse) { _, _ in focus = nil }
        .background {
            if checkScroll {
                FilmLabCreditScrollMarker().allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private func field(_ field: Field, _ label: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).foregroundStyle(Theme.secondaryText)
            // Store exactly what the input method commits. The suggestion lives only in the prompt.
            TextField(label, text: text, prompt: Text(verbatim: placeholder))
                .textFieldStyle(.roundedBorder)
                .focused($focus, equals: field)
                .accessibilityLabel(label)
                .accessibilityIdentifier(field == .name ? "filmlab.export.credit.name" : "filmlab.export.credit.copyright")
        }
    }
}

/// Check launches only. The same scroll view also hosts other Develop modes, so target this section locally.
private struct FilmLabCreditScrollMarker: UIViewRepresentable {
    final class Marker: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self, window != nil else { return }
                var ancestor = superview
                while let view = ancestor {
                    if let scroll = view as? UIScrollView {
                        let rect = convert(bounds, to: scroll)
                        let top = max(-scroll.adjustedContentInset.top,
                                      min(rect.minY, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom))
                        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: top), animated: false)
                        return
                    }
                    ancestor = view.superview
                }
            }
        }
    }
    func makeUIView(context: Context) -> Marker { Marker() }
    func updateUIView(_ view: Marker, context: Context) {}
}
