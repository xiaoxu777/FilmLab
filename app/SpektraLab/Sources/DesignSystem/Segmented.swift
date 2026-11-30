//  Segmented.swift — one choice among a few, as one control.
//
//  The desktop's `SegmentedSwitch` (1.2.2), sized for a finger: one track, one
//  white thumb in the app's selection language, and the unselected sides in
//  readable secondary ink. `seg` in gen_flow.py and `seg_control` in gen.py are
//  this control on two grounds — the field colour inside a grouped row, the
//  card colour on the bare page.
//
//  A plain view with a tap gesture per segment, as on the desktop: the thumb
//  slides between segments, which a row of separate buttons cannot do.

import SwiftUI
import UIKit

private struct IndependentSegmentsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var filmLabIndependentSegments: Bool {
        get { self[IndependentSegmentsKey.self] }
        set { self[IndependentSegmentsKey.self] = newValue }
    }
}

struct SegmentedSwitch<Option: Hashable>: View {
    let options: [Option]
    @Binding var selection: Option
    let title: (Option) -> String
    /// Each segment's width; nil shares the width the control is given.
    var segmentWidth: CGFloat? = nil
    var height: CGFloat = 28
    var track: Color = Theme.field
    var size: CGFloat = 12.5
    /// Options that are shown and cannot be chosen (Export, with the original
    /// away: 12 MP and Full).
    var disabled: Set<Option> = []
    /// Check-only row name; nil leaves ordinary controls untouched.
    var personalizeWalk: String? = nil
    @Namespace private var thumb
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.filmLabIndependentSegments) private var independent
    @Environment(\.filmLabColumnOuter) private var columnOuter
    @Environment(\.filmLabColumnRising) private var columnRising
    @State private var driver = SegmentThumbDriver()

    private func choose(_ option: Option) {
        guard option != selection, !disabled.contains(option) else { return }
        if independent {
            // Commit the layer's spring BEFORE dirtying the photo's view graph. Core Animation
            // advances it in the render server even while SwiftUI lays out the changed cards.
            driver.view?.move(to: options.firstIndex(of: option) ?? 0, reduce: reduce)
            CATransaction.flush()
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { selection = option }
        } else {
            selection = option
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let on = option == selection
                let off = disabled.contains(option)
                Text(title(option))
                    .font(Theme.Font.ui(size, independent ? .medium : (on ? .semibold : .medium)))
                    // Native copies own visible ink in the independent path. These labels keep
                    // SwiftUI's sizing, taps and accessibility, without a second ink animation.
                    .foregroundStyle(independent ? Color.clear : (on ? Theme.onSelection : Theme.secondaryText))
                    .animation(independent ? nil : FilmLabSpring.select(reduce: reduce), value: selection)
                    .opacity(off ? Theme.disabledOpacity : 1)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(maxWidth: segmentWidth == nil ? .infinity : nil)
                    .frame(width: segmentWidth, height: height)
                    .background {
                        if on && !independent {
                            Capsule().fill(Theme.selection).padding(2)
                                .matchedGeometryEffect(id: "thumb", in: thumb, properties: FilmLabSpring.reduced(reduce) ? [] : .frame)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard !on, !off else { return }
                        choose(option)
                    }
                    .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            }
        }
        .background {
            if independent {
                SegmentLayerThumb(driver: driver, index: options.firstIndex(of: selection) ?? 0,
                                  titles: options.map(title), disabled: options.map { disabled.contains($0) },
                                  size: size, reduce: reduce)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        .background(Capsule().fill(track))
        .animation(independent ? nil : FilmLabSpring.select(reduce: reduce), value: selection)
        .onAppear {
            if let row = personalizeWalk {
                FilmLabPersonalizeCheck.walkTrace("row appear row=\(row) driver=\(ObjectIdentifier(driver)) outer=\(columnOuter) rising=\(columnRising)")
            }
        }
        .onDisappear {
            if let row = personalizeWalk {
                FilmLabPersonalizeCheck.walkTrace("row disappear row=\(row) driver=\(ObjectIdentifier(driver)) outer=\(columnOuter) rising=\(columnRising)")
            }
        }
        .task {
            guard let row = personalizeWalk else { return }
            FilmLabPersonalizeCheck.walkTrace("row task start row=\(row) driver=\(ObjectIdentifier(driver))")
            defer { FilmLabPersonalizeCheck.walkTrace("row task end row=\(row) driver=\(ObjectIdentifier(driver)) cancelled=\(Task.isCancelled)") }
            // The probe presses the same entry point, including the pre-commit layer flush.
            await FilmLabPersonalizeCheck.runWalk(row: row, options: options,
                selection: Binding(get: { selection }, set: { choose($0) }), reduce: reduce)
        }
    }
}

@MainActor
private final class SegmentThumbDriver {
    weak var view: SegmentThumbView?
}

private struct SegmentLayerThumb: UIViewRepresentable {
    let driver: SegmentThumbDriver
    let index: Int
    let titles: [String]
    let disabled: [Bool]
    let size: CGFloat
    let reduce: Bool

    func makeUIView(context: Context) -> SegmentThumbView {
        let view = SegmentThumbView()
        driver.view = view
        return view
    }

    func updateUIView(_ view: SegmentThumbView, context: Context) {
        view.configure(titles: titles, disabled: disabled, size: size)
        view.setInk(UIColor(Theme.selection).resolvedColor(with: view.traitCollection).cgColor)
        view.move(to: index, reduce: reduce)
    }
}

/// The independent control's glyphs are laid out once in two identical weights/positions.
/// One mask clips the static selection fill and selected ink together. Only its pill shape
/// slides in the render server while the edit holds the main thread; paint and glyphs cannot
/// drift apart. Reduce Motion cross-fades the old and new shapes in that same mask.
private final class SegmentThumbView: UIView {
    private var titles: [String] = []
    private var disabled: [Bool] = []
    private var pointSize: CGFloat = 0
    private var count: Int { max(1, titles.count) }
    private var index = -1
    private var laidOut = CGSize.zero
    private let selectedContent = UIView()
    private let selectionMask = CALayer()
    private let pillShape = CALayer()
    private let fadingShape = CALayer()
    private var secondaryLabels: [UILabel] = []
    private var selectedLabels: [UILabel] = []

    init() {
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        fadingShape.opacity = 0
        pillShape.backgroundColor = UIColor.black.cgColor
        fadingShape.backgroundColor = UIColor.black.cgColor
        selectionMask.addSublayer(fadingShape); selectionMask.addSublayer(pillShape)
        selectedContent.layer.mask = selectionMask
        addSubview(selectedContent)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(titles: [String], disabled: [Bool], size: CGFloat) {
        guard self.titles != titles || self.disabled != disabled || pointSize != size else { return }
        self.titles = titles; self.disabled = disabled; pointSize = size
        secondaryLabels.forEach { $0.removeFromSuperview() }
        selectedLabels.forEach { $0.removeFromSuperview() }
        func labels(color: UIColor, in host: UIView) -> [UILabel] {
            titles.enumerated().map { i, title in
                let label = UILabel()
                label.text = title; label.font = .systemFont(ofSize: size, weight: .medium)
                label.textColor = color; label.textAlignment = .center
                label.alpha = disabled[i] ? CGFloat(Theme.disabledOpacity) : 1
                host.addSubview(label)
                return label
            }
        }
        secondaryLabels = labels(color: UIColor(Theme.secondaryText), in: self)
        selectedLabels = labels(color: UIColor(Theme.onSelection), in: selectedContent)
        bringSubviewToFront(selectedContent)
        place()
    }

    func setInk(_ color: CGColor) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        selectedContent.layer.backgroundColor = color
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != laidOut else { return }
        laidOut = bounds.size
        place()
    }

    private func place() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let width = bounds.width / CGFloat(count)
        selectedContent.frame = bounds; selectionMask.frame = selectedContent.bounds
        for i in secondaryLabels.indices {
            let frame = CGRect(x: CGFloat(i) * width, y: 0, width: width, height: bounds.height)
            secondaryLabels[i].frame = frame; selectedLabels[i].frame = frame
        }
        pillShape.bounds = CGRect(x: 0, y: 0, width: max(0, width - 4), height: max(0, bounds.height - 4))
        pillShape.cornerRadius = pillShape.bounds.height / 2
        pillShape.position = CGPoint(x: width * (CGFloat(max(0, index)) + 0.5), y: bounds.midY)
        CATransaction.commit()
    }

    func move(to next: Int, reduce: Bool) {
        guard next != index else { return }
        let first = index < 0 || bounds.width == 0
        let from = pillShape.presentation()?.position ?? pillShape.position
        index = next
        place()
        for shape in [pillShape, fadingShape] { shape.removeAllAnimations() }
        guard !first, !FilmLabSpring.still else { return }
        // The fill and dark labels stay fixed in control coordinates; all motion belongs
        // to their shared mask, including when an in-flight spring is interrupted.
        let start = CACurrentMediaTime()
        if FilmLabSpring.reduced(reduce) {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            fadingShape.bounds = pillShape.bounds
            fadingShape.cornerRadius = pillShape.cornerRadius; fadingShape.position = from
            CATransaction.commit()
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.beginTime = start
            fade.fromValue = 1; fade.toValue = 0; fade.duration = 0.15
            fadingShape.add(fade, forKey: "fade")
            fade.fromValue = 0; fade.toValue = 1
            pillShape.add(fade, forKey: "fade")
        } else {
            let spring = CASpringAnimation(keyPath: "position.x")
            let omega = 2 * Double.pi / 0.34
            spring.mass = 1; spring.stiffness = omega * omega; spring.damping = 2 * 0.74 * omega
            spring.fromValue = from.x; spring.toValue = pillShape.position.x
            spring.duration = spring.settlingDuration; spring.beginTime = start
            pillShape.add(spring, forKey: "select")
        }
    }
}
