import SwiftUI

/// The presets of the "…" menu: one sheet, and nothing over it. Saving a preset is the sheet's own second page, and a
/// preset is renamed in its own row (2026-12-26: both used to open over the sheet — a sheet on a sheet, and an alert on
/// a sheet). What each does is unchanged: the same name field and groups, the same Save and Cancel, Undo Delete.
struct PresetSheet: View {
    let session: OpenFrameSession
    @Environment(AppServices.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var renaming: LookPreset?
    @State private var rename = ""
    @State private var missing: String?
    @FocusState private var renameFocused: Bool

    var body: some View {
        NavigationStack {
            List {
                if let missing { Text(missing).foregroundStyle(.red) }
                if let error = model.presets.error { Text(error).foregroundStyle(.red) }
                Section(L("Presets")) {
                    if model.presets.presets.isEmpty { Text(L("No presets yet")).foregroundStyle(Theme.secondaryText) }
                    ForEach(model.presets.presets) { preset in
                        if renaming?.id == preset.id { renameRow } else { row(preset) }
                    }
                    if model.presets.canRestore { Button(L("Undo Delete")) { model.presets.restoreDeleted() } }
                }
                Section {
                    Button(L("Save Preset")) { cancelRename(); saving = true }
                        .disabled(!model.presets.canWrite)
                }
            }
            .navigationTitle(L("Presets")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Done")) { dismiss() } } }
            .navigationDestination(isPresented: $saving) { PresetSaveForm(session: session) }
        }
        // Return and Escape are the row's while a name is being typed, the second page's while it is up.
        .macPageActions(confirmTitle: renaming == nil ? L("Done") : L("Save"), confirmEnabled: !saving,
                        cancelEnabled: !saving,
                        confirm: { if renaming == nil { dismiss() } else { commitRename() } },
                        cancel: { if renaming == nil { dismiss() } else { cancelRename() } })
        #if DEBUG
        // MacDriver's `presetApply`: the preset of that name pressed, for a check without a mouse.
        .onReceive(NotificationCenter.default.publisher(for: MacDriver.presetApply)) { n in
            if let name = n.object as? String, let preset = model.presets.presets.first(where: { $0.name == name }) { apply(preset) }
        }
        #endif
    }

    /// A preset: the whole row applies it (it was only the name's own letters), its menu at the end.
    private func row(_ preset: LookPreset) -> some View {
        HStack {
            Button { apply(preset) } label: {
                Text(preset.name).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                Button(L("Rename")) { renaming = preset; rename = preset.name; renameFocused = true }
                Button(L("Delete"), role: .destructive) { model.presets.delete(preset.id) }
            } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                .accessibilityLabel(preset.name + ", " + L("Presets"))
        }
    }

    /// The row being renamed: the name's field in the name's place, Save and Cancel in the menu's.
    private var renameRow: some View {
        HStack(spacing: 10) {
            TextField(L("Name"), text: $rename).submitLabel(.done)
                .focused($renameFocused)
                .onSubmit { commitRename() }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .accessibilityIdentifier("presets.rename.field")
            Button(L("Cancel")) { cancelRename() }.buttonStyle(.borderless).foregroundStyle(Theme.secondaryText)
            Button(L("Save")) { commitRename() }.buttonStyle(.borderless)
        }
        .onAppear { renameFocused = true }
    }

    private func commitRename() {
        if let p = renaming { _ = model.presets.rename(p.id, to: rename) }
        renaming = nil
    }
    private func cancelRename() { renaming = nil }

    private func apply(_ preset: LookPreset) {
        if let line = preset.clip.missingMaterialsLine { missing = line; return }
        // One step of the frame's history, named for the preset (PRD-F §3.3).
        session.recording(.preset, .preset(preset.name)) { model.applyLook(preset.clip, to: session) }
        dismiss()
    }
}

/// Save Preset as a sheet of its own (the snapshot harness draws it alone).
struct PresetSaveSheet: View {
    let session: OpenFrameSession
    var body: some View { NavigationStack { PresetSaveForm(session: session) } }
}

/// Save Preset's form: the presets sheet's second page (`PresetSheet`), Cancel and Save where they were.
struct PresetSaveForm: View {
    let session: OpenFrameSession
    @Environment(AppServices.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var picked = ClipboardGroup.defaultSelection

    var body: some View {
        Form {
            TextField(L("Name"), text: $name).submitLabel(.done)
                .onSubmit { save() }
            SettingsGroupPicker(picked: $picked, edit: session.transferableSettings)
            if let error = model.presets.error { Text(error).foregroundStyle(.red) }
        }
        .navigationTitle(L("Save Preset")).navigationBarTitleDisplayMode(.inline)
        // Cancel is the way back, as it was the way out of the sheet this used to be.
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { Button(L("Save")) { save() }.disabled(!canSave) }
        }
        .macPageActions(confirmTitle: L("Save"), confirmEnabled: canSave, confirm: save, cancel: { dismiss() })
    }
    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !picked.isEmpty && model.presets.canWrite
    }
    private func save() {
        guard canSave else { return }
        if model.presets.save(name: name, clip: session.clip(groups: picked, sourceName: "")) {
            dismiss()
        }
    }

}

/// Nine V5 rows (HDR the ninth, 2026-11-06); EngineRouter expands to independent
/// canonical leaves. **Decode is a box over its four parts** (2.4.1, `ClipboardGroup.decodeParts`): Exposure,
/// Temperature, Tint and Curve, each a box of its own under it; Decode's own box ticks or unticks all four, and shows
/// a dash while only some are (`Toggle(sources:)`, SwiftUI's mixed state).
struct SettingsGroupPicker: View {
    @Binding var picked: Set<ClipboardGroup>
    let edit: FrameEdit
    // Decode is Film & Paper's since 2026-10-24 (the exposure, the white balance and the curve); Scene Placement
    // has no control left to set it. HDR is offered only while a screen shows it (`ClipboardGroup.offered`).
    private let afterDecode: [ClipboardGroup] = [.format, .filmEdgeAndDateBack, .hdr]
    private let darkroom: [ClipboardGroup] = [.enlarger, .couplers, .preflash]
    var body: some View {
        row(.filmAndPaper)
        decode
        ForEach(afterDecode.filter { ClipboardGroup.offered.contains($0) }) { row($0) }
        DisclosureGroup(L("Darkroom")) { ForEach(darkroom) { row($0) } }
        ForEach([ClipboardGroup.light, .curve, .colour, .lens].filter { $0.layer2Tool != nil || ClipboardGroup.offered.contains($0) }) { row($0) }
        // PRD-E §9 q10: a copy and a preset carry no mask layer in M1 (`SettingsClip`).
        if FeatureFlags.maskLayers {
            Text(L("Mask layers are not copied.")).font(Theme.Font.note).foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("copy.masks-note")
        }
    }

    /// Decode's box over its parts, and the parts under it, inset as Edit's rows under a tool's name are.
    @ViewBuilder private var decode: some View {
        Toggle(sources: ClipboardGroup.decodeParts.map(ticked), isOn: \.self) {
            Text(ClipboardGroup.decode.title)
        }
        .tint(Theme.accent).frame(minHeight: 44)
        .accessibilityIdentifier("copy.group.decode")
        ForEach(ClipboardGroup.decodeParts) { part in
            row(part, title: part.partTitle).padding(.leading, 20)
        }
    }

    private func ticked(_ group: ClipboardGroup) -> Binding<Bool> {
        Binding(get: { picked.contains(group) }, set: { on in
            if on { picked.insert(group) } else { picked.remove(group) }
        })
    }

    private func row(_ group: ClipboardGroup, title: String? = nil) -> some View {
        Toggle(isOn: ticked(group)) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title ?? group.title)
                Text(group.summary(of: edit)).font(.caption).foregroundStyle(Theme.secondaryText).lineLimit(2)
            }
            // The row has one thing to do: its words do it too, not the switch alone.
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            .onTapGesture { ticked(group).wrappedValue.toggle() }
        }.tint(Theme.accent).frame(minHeight: 44)
    }
}
