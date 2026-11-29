//  FilmLabPersonalizeSignature.swift — bring a signature from paper into the ordinary PNG watermark library.

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct FilmLabSignatureSheet: View {
    let use: @MainActor (Data) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var source: FilmLabSignaturePaper.Source?
    @State private var sourceID = UUID()
    @State private var request = UUID()
    @State private var result: FilmLabSignaturePaper.Result?
    @State private var strength = 0.5
    @State private var processing = false
    @State private var dropping = false
    @State private var saving = false
    @State private var note: String?

    var body: some View {
        if #available(iOS 18.0, macCatalyst 18.0, *) {
            content.presentationSizing(.fitted)
        } else {
            content
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("Import signature")).font(Theme.Font.ui(18, .semibold)).foregroundStyle(Theme.text)
            Button { pick() } label: {
                ZStack {
                    WatermarkCheckerboard(cell: 12).brightness(-0.25)
                    if let result {
                        Image(uiImage: UIImage(cgImage: result.image)).resizable().scaledToFit().padding(20)
                    } else {
                        VStack(spacing: 10) {
                            Image(systemName: "photo.badge.plus").font(.system(size: 30))
                            Text(L("Choose photo or PNG")).font(Theme.Font.ui(16, .medium))
                        }.foregroundStyle(Theme.secondaryText)
                    }
                    if processing { ProgressView() }
                }
                .frame(maxWidth: .infinity).frame(height: 220)
                .background(Color(white: 0.09))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(dropping ? Theme.accent : Theme.rule))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(saving)
            .onDrop(of: [UTType.fileURL.identifier, UTType.image.identifier], isTargeted: $dropping, perform: drop)
            .accessibilityLabel(L("Choose photo or PNG"))
            .accessibilityIdentifier("filmlab.personalize.signature.image")
            HStack {
                Text(L("Sign on white paper, then take a photo.")).font(Theme.Font.ui(12)).foregroundStyle(Theme.secondaryText)
                Spacer(minLength: 8)
                if source != nil {
                    Button(L("Choose another")) { pick() }.buttonStyle(FilmLabPanelButtonStyle()).disabled(saving)
                }
                Button(L("Paste")) { paste() }.buttonStyle(FilmLabPanelButtonStyle()).disabled(saving)
            }
            if let source, !source.transparent {
                HStack(spacing: 12) {
                    Text(L("Ink strength")).font(Theme.Font.ui(13, .medium))
                    Slider(value: $strength, in: 0...1).disabled(saving)
                        .accessibilityLabel(L("Ink strength"))
                }
            }
            if let note {
                Text(note).font(Theme.Font.ui(12)).foregroundStyle(Theme.danger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Spacer()
                Button(L("Cancel")) { dismiss() }
                    .buttonStyle(FilmLabPanelButtonStyle()).keyboardShortcut(.cancelAction).disabled(saving)
                Button(L("Use")) { save() }
                .buttonStyle(FilmLabPanelButtonStyle(primary: true)).keyboardShortcut(.defaultAction)
                .disabled(saving || processing || result == nil)
            }
        }
        .frame(width: 460).fixedSize(horizontal: false, vertical: true)
        .padding(24).background(Theme.background)
        .interactiveDismissDisabled(saving)
        .task {
            if let path = FilmLabPersonalizeCheck.signatureImage {
                await load(URL(fileURLWithPath: path))
            }
        }
        .task(id: "\(sourceID)|\(strength)") { await render() }
    }

    private func pick() {
        Task { @MainActor in
            guard let url = await MacOpenPanel.choose(multiple: false)?.first else { return }
            await load(url)
        }
    }
    private func paste() {
        let board = UIPasteboard.general
        for type in [UTType.png, .jpeg, .tiff, .heic] {
            if let data = board.data(forPasteboardType: type.identifier) {
                Task { await load(data) }; return
            }
        }
        guard let image = board.image else { note = L("No signature found."); return }
        Task {
            let data = await Task.detached(priority: .userInitiated) { image.pngData() }.value
            if let data { await load(data) } else { note = L("No signature found.") }
        }
    }
    private func load(_ url: URL) async {
        let token = UUID(); request = token; processing = true; result = nil; note = nil
        source = nil; sourceID = UUID()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = await Task.detached(priority: .userInitiated) { try? Data(contentsOf: url, options: .mappedIfSafe) }.value
        guard request == token, !Task.isCancelled else { return }
        guard let data else { processing = false; note = L("No signature found."); return }
        await load(data)
    }
    private func load(_ data: Data) async {
        let token = UUID(); request = token; processing = true; result = nil; note = nil
        source = nil; sourceID = UUID()
        let made = await Task.detached(priority: .userInitiated) { FilmLabSignaturePaper.load(data) }.value
        guard request == token, !Task.isCancelled else { return }
        source = made; sourceID = UUID()
        if made == nil { processing = false; note = L("No signature found.") }
    }
    private func render() async {
        guard let source else { return }
        processing = true; note = nil
        let amount = strength
        let made = await Task.detached(priority: .userInitiated) { FilmLabSignaturePaper.extract(source, strength: amount) }.value
        guard !Task.isCancelled else { return }
        result = made; processing = false
        if made == nil { note = L("No signature found.") }
        if made != nil, FilmLabPersonalizeCheck.signatureUse, FilmLabPersonalizeCheck.consume(.signatureUse) { save() }
    }
    private func save() {
        guard let result, !processing, !saving else { return }
        saving = true
        Task { @MainActor in
            note = await use(result.png); saving = false
            if note == nil { dismiss() }
        }
    }
    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard !saving, let provider = providers.first else { return false }
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url = item as? URL ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                Task { @MainActor in
                    if let url { await load(url) } else { note = L("No signature found.") }
                }
            }
            return true
        }
        guard let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
            Task { @MainActor in
                if let data { await load(data) } else { note = L("No signature found.") }
            }
        }
        return true
    }
}
