//  HighDynamicRangeGroup.swift — 解码 › 高动态范围 (High Dynamic Range): the print's EDR, the picture's HDR and its peak.
//
//  The owner, 2026-11-09 (PRD-B items 2, 3 and 6): one collapsible row under 解码 holding, in order,
//
//  1. **Extended Dynamic Range (EDR)**, the 1.x print switch restored (`FilmParams.extendedDynamicRange`, on the
//     wire as `effectiveExtendedDynamicRange`; 1.x 57bf22c6's checked item in the Paper pill). It changes the
//     **print**: the paper's calibrated luminance curve deepens shadows and brightens highlights within SDR,
//     preserving the middle exactly. It is visible on any screen. It stands down, with
//     its reason under it, where nothing is printed: a scanned film (No Print Profile) and a Digital
//     Intermediate, as in 1.x. **Not the screen's EDR** (the canvas past SDR white): that is item 2's, and the
//     two are kept apart here, in the model and in the strings.
//  2. **Enable HDR**, the per-picture switch of the 2026-11-06 port (`FrameEdit.hdr`, D5). **Greyed, never
//     hidden**, while no screen of this Mac can show EDR (`HDRDisplays.showsHDR`, any attached screen's
//     *potential* headroom), and it comes back live when one is attached or the window moves onto one. Greyed
//     too while EDR is on (the engine measures the curve on the print without EDR and refuses it with EDR on,
//     API-SPEC §19.2), or where the engine gave the session no curve.
//  1b. **EDR Amount** (`FilmParams.edrAmount`, API-SPEC §26, the owner 2026-11-25: "EDR 功能应该可以手动调整应用多少吧"):
//     0–100 % of the paper's EDR table, laid on after the print (`edr_amount`); 100 % is today's EDR, 0 % the print
//     without it. Greyed while EDR is off or stands down.
//  3. **HDR Peak Brightness** (`FrameEdit.hdrPeak`, stops over SDR white): the curve's H. 2 stops (H 4,
//     `A_H4`) is today's picture. Disabled while HDR is off.
//
//  **Round 9 (2026-12-03, the owner: "EDR 效果我感觉不明显")**: the owner had print EDR on by default, which never goes
//  past SDR white (measured: Portra/Endura paper white 0.68, EDR on lifts a lamp shot's peak to 0.94), and it greyed
//  the screen's HDR. So 2 and 3 are now one slider, **高光亮度**, first in the group: 关 is Enable HDR off (today's SDR
//  picture); moved up it is Enable HDR at that peak and turns print EDR off in the same step; print EDR switched on
//  turns it back to 关. The EDR row says it only adds contrast on a screen that can show HDR. `round9/edr9-report.md`.
//
//  The first two are print and picture; the third is the picture's HDR only. Undo is the page's
//  (`OpenFrameSession.change`); Copy Settings carries all three as its HDR group (`ClipboardGroup.hdr`).
//
//  Placement (PRD-B's conflict): item 2 said "under 应用胶片模拟", item 6 "in 解码 › 高动态范围". On the Mac's column
//  应用胶片模拟 is not inside 解码 — it is the switch under it — so item 6's layout wins: the group is 解码's last
//  part, and so the row directly above 应用胶片模拟.

import SwiftUI

struct HighDynamicRangeGroup: View {
    let session: OpenFrameSession
    private var prefs: DevelopPanelPrefs { .shared }
    private var displays: HDRDisplays { .shared }

    /// The group's height folded: its header (`ColumnSectionHeader`, no hairline).
    static var titleHeight: CGFloat { FoldHeader<EmptyView, EmptyView>.height }
    /// Decode's sub-sections' indent: their chevron under Decode's name.
    static let indent: CGFloat = 18

    private var edit: FrameEdit { session.edit }
    private var params: FilmParams { edit.params }

    /// Why EDR stands down, or nil where it applies (a print profile renders).
    private var edrReason: String? {
        if !edit.appliesFilm { return L("Off with film emulation off") }
        if params.digitalIntermediate { return L("A Digital Intermediate is not printed") }
        if params.scanFilm { return L("A scanned film is not printed") }
        return nil
    }

    /// The line under the greyed EDR switch: why, in plain words (the owner, 2026-12-21: "加个小说明吧，为什么会是灰色的").
    /// EDR is the paper's, so it says what kept the paper away — a slide is always scanned, No Paper prints nothing —
    /// and, where the picture can still be made brighter, what does that. Its own keys: Enlarger's reasons are terse.
    private var edrStandsDownNote: String? {
        guard edrReason != nil else { return nil }
        let why: String
        if !edit.appliesFilm {
            why = L("Film emulation is off, so nothing is printed on paper. EDR is the paper's, so it has nothing to work on.")
        } else if params.digitalIntermediate {
            why = L("A Digital Intermediate is never printed on paper. EDR is the paper's, so it has nothing to work on.")
        } else if StockCatalog.shared.isSlide(params.filmStock) {
            why = L("A slide film is scanned as it is, never printed on paper. EDR is the paper's, so it has nothing to work on.")
        } else {
            why = L("No Paper is chosen, so nothing is printed. EDR is the paper's, so it has nothing to work on.")
        }
        // Not for a Digital Intermediate: the engine refuses Enable HDR's curve there (API-SPEC §19.2).
        guard highlightEnabled, !params.digitalIntermediate else { return why }
        return why + "\n" + L("For brighter highlights, use Highlight Brightness above.")
    }

    @Environment(AppServices.self) private var model

    /// Under this the slider reads 关 (Enable HDR off); from it up it is the peak, at least the curve's smallest.
    static let offBelow = 0.25
    /// The slider's step: the curve's smallest peak, so one step up from 关 is on.
    static let stepStops = FrameEdit.peakStopsRange.lowerBound

    /// 高光亮度 can be moved: a screen that shows HDR, the film applied, a system that writes maps, and a curve —
    /// or print EDR on, which stands down when the slider moves up (the engine gives no curve while it is on).
    private var highlightEnabled: Bool {
        displays.showsHDR && edit.appliesFilm && HDRGainMap.supported
            && (session.hdr?.curve != nil || params.effectiveExtendedDynamicRange)
    }
    private var highlightNote: String? {
        if !displays.showsHDR { return L("No screen of this Mac can show HDR") }
        return nil
    }

    /// 关 (0) or the peak in stops over SDR white. Moving it up turns Enable HDR on and the print's EDR off, in the
    /// one step the slider's drag is (`editing(.print)`); down to 关 turns Enable HDR off and keeps the peak.
    private var highlightBinding: Binding<Double> {
        Binding(get: { edit.hdr ? edit.hdrPeak : 0 },
                set: { v in
                    session.change { e in
                        if v < Self.offBelow {
                            e.hdr = false
                        } else {
                            e.hdr = true
                            e.hdrPeak = max(v, FrameEdit.peakStopsRange.lowerBound)
                            if e.params.extendedDynamicRange { e.params.extendedDynamicRange = false }
                        }
                    }
                })
    }
    /// Enable HDR as it was when the gesture began (nil between gestures).
    @State private var highlightWasOn: Bool?

    /// The drag's step, and at its end what is remembered for photographs that never chose (as `switchHDR` /
    /// `switchEDR` do: never both on by default) — **only when the gesture switched 关 ↔ on**. A peak moved on a
    /// photo already on (+2 → +3) is that photo's alone and leaves the defaults, and so every photo that inherits
    /// them, as they were (keeper9 round 9, review B #4). Every way in — drag, scrub, a typed value, the
    /// double-click to rest — comes through here (`ValueSlider` wraps each in editing true/false).
    private func highlightEditing(_ editing: Bool) {
        session.editing(.print)(editing)
        if editing { if highlightWasOn == nil { highlightWasOn = edit.hdr }; return }
        let was = highlightWasOn
        highlightWasOn = nil
        let on = edit.hdr
        guard let was, was != on else { return }
        if model.settings.hdrByDefault != on { model.settings.hdrByDefault = on }
        if on, model.settings.edrByDefault { model.settings.edrByDefault = false }
    }
    /// Print EDR switched on turns 高光亮度 off in the same step (the two cannot run together); off as before.
    private func switchPrintEDR(_ on: Bool) {
        if on, edit.hdr {
            session.change { e in e.hdr = false; e.params.extendedDynamicRange = true }
            if model.settings.edrByDefault != true { model.settings.edrByDefault = true }
        } else {
            session.switchEDR(on)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            title
            FilmLabFoldBody(open: !prefs.hdrCollapsed) {
                // 高光亮度 first (round 9, the owner: "EDR 效果我感觉不明显"): the one control that uses the screen's
                // headroom. 关 is the SDR picture, as before; moved up it is Enable HDR at that peak.
                ValueSlider(title: L("Highlight Brightness"), value: highlightBinding,
                            range: 0...FrameEdit.peakStopsRange.upperBound, rest: 0,
                            // Half-stop steps (review 2 #9): VoiceOver's adjust moves one step, so from 关 it lands on
                            // +0.5 EV (on) and from +0.5 back on 关 (off); a drag lands on the same steps, typing does not.
                            step: Self.stepStops,
                            text: { $0 < Self.offBelow ? L("Off") : String(format: "+%.1f EV", $0) }, detentAtRest: true,
                            labelWidth: Self.labelWidth(L("Highlight Brightness")),
                            onEditingChanged: highlightEditing)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .accessibilityIdentifier("v5.develop.hdr-peak")
                    .rowEnabled(highlightEnabled)
                if let highlightNote {
                    Text(highlightNote).font(Theme.Font.ui(10.5)).foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.bottom, 4)
                }
                toggleRow(L("Extended Dynamic Range (EDR)"),
                          note: edrStandsDownNote ?? (displays.showsHDR ? L("Contrast only; the screen gets no brighter")
                                                                : L("Brighter highlights, deeper shadows; midtones unchanged")),
                          isOn: Binding(get: { params.extendedDynamicRange },
                                        set: { on in switchPrintEDR(on) }),
                          id: "v5.develop.edr", enabled: edrReason == nil) {
                    FilmLabHelpButton(id: "edr", title: L("Extended Dynamic Range (EDR)"),
                                      text: L("When on, highlights are brighter, shadows are deeper and midtones stay unchanged. Cannot be used with HDR."),
                                      note: L("Unavailable with film emulation off, scanned film or a Digital Intermediate.")) {
                        FilmLabEDRDemo()
                    }
                }
                // EDR 应用多少 (API-SPEC §26; the owner, 2026-11-25): 0 % is the print without EDR, 100 % today's EDR.
                ValueSlider(title: L("EDR Amount"), value: session.binding(\.params.edrAmount),
                            range: 0...1, rest: 1,
                            text: { "\(Int(($0 * 100).rounded()))%" }, detentAtRest: true,
                            labelWidth: Self.labelWidth(L("Highlight Brightness")),
                            onEditingChanged: session.editing(.print))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
                    .accessibilityIdentifier("v5.develop.edr-amount")
                    .rowEnabled(edrReason == nil && params.extendedDynamicRange)
            }
        }
        .filmLabAdjustmentCard(nested: true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("v5.develop.hdr-group")
    }

    /// The slider's name column: the slider's 92 pt at least, else the name's own width in the slider's type —
    /// "HDR Peak Brightness" is wider than 92 pt, and a name is never cut to "…" (memory `ui-text-fit-and-density`).
    static func labelWidth(_ title: String) -> CGFloat {
        let font = UIFont.systemFont(ofSize: 13.5, weight: .semibold)
        return max(92, ((title as NSString).size(withAttributes: [.font: font]).width + 2).rounded(.up))
    }

    /// The group's own fold: Decode's folding header, a step in, as 放大机's.
    private var title: some View {
        FilmLabSectionHeader(title: L("High Dynamic Range"), folded: prefs.hdrCollapsed, id: "hdr",
                            rule: false, value: ClipboardGroup.hdr.summary(of: edit),
                            toggleFold: { prefs.hdrCollapsed.toggle() })
    }

    /// A switch row as Apply Film Emulation's, with a line under its name that wraps (never "…").
    private func toggleRow<TitleAccessory: View>(_ name: String, note: String?, isOn: Binding<Bool>, id: String,
                                                enabled: Bool = true,
                                                @ViewBuilder titleAccessory: () -> TitleAccessory = { EmptyView() }) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 2) {
                    Text(name).font(Theme.Font.ui(12.5, .medium)).foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .rowEnabled(enabled)
                    titleAccessory()
                }
                if let note {
                    Text(note).font(Theme.Font.ui(10.5)).foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .rowEnabled(enabled)
                }
            }
            Spacer(minLength: 8)
            SpkToggle(isOn: isOn, size: .compact)
                .rowEnabled(enabled)
                .accessibilityLabel(name)
                .accessibilityIdentifier(id)
        }
        .padding(.horizontal, 16).padding(.vertical, 5)
        .frame(minHeight: 32)
    }
}
