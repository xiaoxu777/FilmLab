import SwiftUI
import UIKit

struct FilmLabFontPicker: View {
    let words: String
    let selected: String?
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var families: [FilmLabFonts.Family] = []
    @State private var search = ""
    private var sample: String { words.isEmpty ? L("Your name") : words }
    private var filtered: [FilmLabFonts.Family] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? families : families.filter {
            $0.id.localizedStandardContains(query) || $0.label.localizedStandardContains(query) ||
            $0.faces.contains { $0.id.localizedStandardContains(query) }
        }
    }
    var body: some View {
        if #available(iOS 18.0, macCatalyst 18.0, *) {
            content.presentationSizing(.fitted)
        } else {
            content
        }
    }
    private var content: some View {
        VStack(spacing: 12) {
            HStack {
                Text(L("Font")).font(Theme.Font.ui(18, .semibold))
                Spacer()
                Button(L("Done")) { dismiss() }.buttonStyle(FilmLabPanelButtonStyle())
            }
            TextField(L("Search fonts"), text: $search).textFieldStyle(.roundedBorder)
                .font(Theme.Font.ui(14)).accessibilityIdentifier("filmlab.font.search")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if search.isEmpty {
                        Text(L("Recommended fonts")).font(Theme.Font.ui(12, .semibold)).foregroundStyle(Theme.secondaryText)
                        ForEach(FilmLabFonts.recommended(families, words: sample)) { row($0, group: "recommended") }
                    }
                    Text(L("All fonts")).font(Theme.Font.ui(12, .semibold)).foregroundStyle(Theme.secondaryText).padding(.top, 8)
                    ForEach(filtered) { row($0, group: "all") }
                }
            }
            .accessibilityIdentifier("filmlab.font.list")
        }
        .padding(20).frame(width: 510, height: 590).background(Theme.background).foregroundStyle(Theme.text)
        .task { families = await Task.detached(priority: .userInitiated) { FilmLabFonts.installed() }.value }
    }
    private func row(_ family: FilmLabFonts.Family, group: String) -> some View {
        let face = family.faces.first { $0.id == selected } ?? family.regular
        return HStack(spacing: 10) {
            Button { choose(face.id); dismiss() } label: {
                HStack(spacing: 12) {
                    FilmLabFontSample(words: sample, name: face.id)
                        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 44)
                    Text(family.label).font(Theme.Font.ui(11)).foregroundStyle(Theme.secondaryText)
                        .lineLimit(2).frame(width: 106, alignment: .trailing)
                    if family.faces.contains(where: { $0.id == selected }) {
                        Image(systemName: "checkmark").foregroundStyle(Theme.accent)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(family.label)
            if family.faces.count > 1 {
                Menu {
                    ForEach(family.faces) { variant in
                        Button(variant.style) { choose(variant.id); dismiss() }
                    }
                } label: { Image(systemName: "chevron.down").frame(width: 32, height: 44) }
                .buttonStyle(.plain).accessibilityLabel(L("Font style"))
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
        .accessibilityIdentifier("filmlab.font.\(group).\(family.id)")
    }
}

private actor FilmLabFontSamples {
    static let shared = FilmLabFontSamples()
    private let cache = NSCache<NSString, CGImage>()
    init() { cache.totalCostLimit = 12 * 1024 * 1024 }
    func image(_ words: String, name: String) -> CGImage? {
        let key = "\(name)|\(words)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let made = FilmLabFonts.image(words, postScriptName: name, points: 48, maxWidth: 560, maxHeight: 78) else { return nil }
        cache.setObject(made, forKey: key, cost: made.bytesPerRow * made.height)
        return made
    }
}
struct FilmLabFontSample: View {
    let words: String
    let name: String
    var alignment: Alignment = .leading
    @State private var image: CGImage?
    var body: some View {
        Group {
            if let image {
                Image(uiImage: UIImage(cgImage: image)).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            } else { Color.clear }
        }
        .task(id: "\(name)|\(words)") {
            image = nil
            let made = await FilmLabFontSamples.shared.image(words, name: name)
            if !Task.isCancelled { image = made }
        }
    }
}
