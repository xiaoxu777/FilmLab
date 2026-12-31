import SwiftUI

@MainActor
func filmLabOpenOffline(_ image: MacImage, ids: [MacImage.ID], mode: WorkspaceMode, model: AppServices) -> Bool {
    guard FilmLabSourceStatus.shared.isOffline(image.url) else { return false }
    let store = FilmLabSourceStatus.shared.store
    store?.refreshFrameIndex()
    let id = store?.frameID(path: image.url.path, variant: image.variant, primary: image.isPrimaryVariant) ?? image.develop?.frameID
    guard model.library.frame(id) != nil else { FilmLabSourceStatus.shared.nudge(); return true }
    FilmLabModeMotion.wanted = mode
    MacDevelopWanted.surface = mode == .edit ? .edit : .develop
    let finishing = mode == .personalize || mode == .export
    MacDevelopWanted.step = finishing ? .format : mode == .develop ? .filmAndPaper : nil
    if finishing { FilmLabFinish.shared.page = mode == .export ? .export : .personalize }
    MacLibraryBrowser.shared.fullGrid = false
    Task {
        do { try await MacLibraryUI.store(model).openInDevelop(ids, focus: image.id) }
        catch { MacLibraryActions.shared.refusal = error.localizedDescription }
    }
    return true
}

struct FilmLabSourceTag: View {
    let source: MacSource
    var body: some View {
        if FilmLabSourceStatus.shared.isOffline(source) {
            Button { FilmLabReconnect.shared.present(source: source.id) } label: {
                Text(L("Not connected")).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white).padding(.horizontal, 8).frame(height: 22)
                    .background(Color(red: 0.78, green: 0.15, blue: 0.15), in: Capsule())
            }.buttonStyle(.plain)
        }
    }
}

struct FilmLabSourceBanner: View {
    @Environment(AppServices.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var bright = false

    var body: some View {
        let source = MacLibraryUI.store(model).selectedSource
        let status = FilmLabSourceStatus.shared
        let root = source.flatMap { status.offlineRoots($0).first }
        let back = source?.id == status.reconnectedSource ? status.justReconnected : nil
        let missing = status.missingCount(source?.id)
        let visible = root != nil || back != nil || missing > 0
        VStack(spacing: 0) {
            if visible {
                HStack(spacing: MacMetric.pt(8)) {
                    if let back {
                        Text(L("Reconnected “\(back)”"))
                        Spacer()
                    } else if let root {
                        Text(root.volumeMounted ? L("Originals unavailable · folder “\(root.reason)” moved")
                             : L("Originals unavailable · “\(root.reason)” disconnected"))
                        Spacer()
                        FilmLabReconnectButton(source: source?.id)
                    } else {
                        Text(L("\(missing) originals not found"))
                        Spacer()
                        FilmLabReconnectButton(source: source?.id)
                    }
                }
                .font(MacMetric.font(12, .medium)).foregroundStyle(Theme.secondaryText)
                .padding(.horizontal, MacMetric.pt(12)).frame(height: MacMetric.pt(30))
                .background(bright ? Theme.card : Theme.chrome)
                // The strip has one thing to do, so all of it does it (2026-12-26: only the word 重新连接… took a
                // click). 已重新连接 has nothing to do and takes none.
                .contentShape(Rectangle())
                .onTapGesture { if back == nil { FilmLabReconnect.shared.present(source: source?.id) } }
                .transition(reduce ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity)
        .animation(reduce ? .easeInOut(duration: 0.15) : .spring(duration: 0.32, bounce: 0.08), value: visible)
        .task(id: status.pulse) {
            guard status.pulse > 0, visible else { return }
            withAnimation(.easeOut(duration: 0.15)) { bright = true }
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.35)) { bright = false } }
        }
    }
}

extension View {
    /// Apply inside the scrolling container, on its controls.
    @MainActor func filmLabSourceControls(frame: URL?, mode: WorkspaceMode) -> some View {
        let locked = (mode == .develop || mode == .edit || mode == .personalize) && FilmLabSourceStatus.shared.isOffline(frame)
        return disabled(locked).opacity(locked ? 0.55 : 1)
    }
}

@MainActor
func filmLabSourceDevelopStatus(_ url: URL?) -> String? {
    FilmLabSourceStatus.shared.isOffline(url) ? L("Photo original disconnected") : nil
}

/// Display-only. A cached JPEG never becomes a frame, a decode source or an export input.
struct FilmLabOfflinePicture: View {
    let frame: LibraryFrame
    var developed: DevelopedPicture? = nil
    var maxPixel = 1536
    @State private var pixels: UIImage?
    @State private var loadedID: UUID?
    private struct Key: Equatable { let frame: UUID; let ref: PictureRef?; let pixel: Int; let url: URL? }

    var body: some View {
        let preview = developed?.picture ?? frame.shownDevelop?.picture
        let key = Key(frame: frame.id, ref: preview, pixel: maxPixel, url: frame.picture.fileURL)
        ZStack {
            if loadedID == frame.id, let pixels { Image(uiImage: pixels).resizable().scaledToFit() }
            else { Image(systemName: "externaldrive").foregroundStyle(Theme.dim) }
        }
        .task(id: key) {
            var made: UIImage?
            if let preview { made = await PictureLoading.picture(preview, maxPixel: maxPixel) }
            if made == nil, let url = key.url {
                made = ThumbnailStore.shared.cachedAny(.file(url))
                if made == nil { made = await FilmLabSourceThumbs.shared.read(url) }
            }
            if !Task.isCancelled { pixels = made; loadedID = key.frame }
        }
    }
}
