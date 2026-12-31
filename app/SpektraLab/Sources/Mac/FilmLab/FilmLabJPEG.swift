//  FilmLabJPEG.swift — a JPEG is a picture its camera has already developed.
//
//  The owner, 2026-12-27: "软件导入 jpeg 应该有窗口提示，然后只能加片边和基础二级调色。不能使用胶片模拟". So:
//
//  - **The rule**: a JPEG's frame is made with the film off and locked (`ImportService.frame`, `FrameEdit.lockFilm`):
//    the picture as it is, 二级调色 on top, and the film edge round it (`EdgeOnlyComposite`). A JPEG whose frame was made
//    before the rule keeps its film and its switch: nothing already printed changes.
//  - **The notice**: said once an import that brought JPEGs is over and its page or card is gone (`FilmLabJPEGNoticeHost`),
//    how many and what they can do. 不再提示 keeps it away for good.
//  - **合成** (the owner, 2026-12-28: "也禁掉"): a double exposure and a half-frame pair are made on film and have no other
//    way, so a JPEG goes into neither (`LibraryFrame.mayCombine`), whichever way it is asked: the menu says why, the
//    pickers leave it out and say so, and the makers refuse it. Any JPEG, one from before the rule too. A piece already
//    made with one is as it was.
//
//  A check's copy keeps the film on a JPEG, since most checks develop the repository's two JPEGs, unless it is launched
//  with `--filmlab-jpeg-rule`.

import SwiftUI

enum FilmLabJPEG {
    nonisolated static let extensions: Set<String> = ["jpg", "jpeg", "jpe"]

    nonisolated static func isOne(_ fileName: String) -> Bool {
        extensions.contains((fileName as NSString).pathExtension.lowercased())
    }

    nonisolated static func count(_ urls: [URL]) -> Int { urls.reduce(0) { $0 + (isOne($1.lastPathComponent) ? 1 : 0) } }

    /// Whether the rule keeps this file off film.
    nonisolated static func barred(_ fileName: String) -> Bool { ruled && isOne(fileName) }

    nonisolated static let ruled = !FilmLabCheckCopy.isOne || CommandLine.arguments.contains("--filmlab-jpeg-rule")
}

extension LibraryFrame {
    /// Whether it can be a photograph of a double exposure or a half-frame pair: not a piece itself, and not a JPEG.
    var mayCombine: Bool { !isComposite && !FilmLabJPEG.barred(fileName) }
}

/// Under a photo picker's grid, where the library has JPEGs it leaves out.
struct FilmLabJPEGLeftOut: View {
    var body: some View {
        Text(L("JPEGs can't be combined, so they aren't listed")).font(Theme.Font.ui(12)).foregroundStyle(Theme.secondaryText)
            .accessibilityIdentifier("photo-picker.jpeg")
    }
}

@MainActor
@Observable
final class FilmLabJPEGNotice {
    static let shared = FilmLabJPEGNotice()
    private static let offKey = "filmlab.jpegNotice.off"

    /// A check's: the notice asked for and not shown, since a system alert may leave its parked window for the screen.
    @ObservationIgnored var heldForCheck = false
    @ObservationIgnored let holds = FilmLabCheckCopy.isOne && !CommandLine.arguments.contains("--jpeg-rule-notice")

    /// JPEGs brought in and not yet told of.
    private(set) var pending = 0

    func imported(_ jpegs: Int) {
        guard jpegs > 0, FilmLabJPEG.ruled, !UserDefaults.standard.bool(forKey: Self.offKey) else { return }
        pending += jpegs
    }

    func told(forGood: Bool) {
        pending = 0
        if forGood { UserDefaults.standard.set(true, forKey: Self.offKey) }
    }
}

/// On the window's root: waits for the import's page to be gone and its card to be done, then says it.
struct FilmLabJPEGNoticeHost: ViewModifier {
    @State private var shown = false

    private var ready: Bool {
        FilmLabJPEGNotice.shared.pending > 0 && !MacLibraryBrowser.shared.modal && FilmLabImport.shared.run?.finished != false
            && !FilmLabImport.shared.openingFolder
    }

    func body(content: Content) -> some View {
        content
            .task(id: ready) {
                guard ready else { return }
                // The import page's own way out: an alert asked for while it leaves is dropped.
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                if FilmLabJPEGNotice.shared.holds { FilmLabJPEGNotice.shared.heldForCheck = true } else { shown = true }
            }
            .alert(L("JPEGs can't use film emulation"), isPresented: $shown) {
                Button(L("OK"), role: .cancel) { FilmLabJPEGNotice.shared.told(forGood: false) }
                Button(L("Don't Show Again")) { FilmLabJPEGNotice.shared.told(forGood: true) }
            } message: {
                Text(L("This import has \(FilmLabJPEGNotice.shared.pending) JPEG photos. The camera has already developed them, so they can only be graded and given a film edge. To use film emulation, import RAW files."))
            }
    }
}

/// 冲洗's column on a JPEG, in place of the film, the paper, the decode (a RAW's alone) and the grain: what it can have
/// instead, and where. 普通版 has no 二级调色, so the basic tools stand under this there (`FilmLabJPEGBasics`).
struct FilmLabJPEGNote: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L("JPEGs can't use film emulation")).font(Theme.Font.ui(12.5, .semibold)).foregroundStyle(Theme.text)
            Text(FeatureFlags.simpleWindow
                 ? L("Grade it below, or add a film edge in \(WorkspaceMode.personalize.title).")
                 : L("Grade it in \(WorkspaceMode.edit.title), or add a film edge in \(WorkspaceMode.personalize.title)."))
                .font(Theme.Font.ui(12)).foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .filmLabAdjustmentCard()
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("v5.develop.jpeg")
    }
}

/// 普通版's grade of a JPEG: 二级调色's own basic tools, on the same settings.
struct FilmLabJPEGBasics: View {
    let session: OpenFrameSession
    @Binding var state: AdjustState
    static let tools: Set<AdjustTool> = [.brightness, .contrast, .tone, .temperature, .vibrance, .saturation]

    var body: some View {
        VStack(spacing: 0) {
            FilmLabJPEGNote()
            AdjustColumn(session: session, state: $state, tools: { Self.tools.contains($0) })
        }
    }
}
