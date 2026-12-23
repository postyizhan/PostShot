// SPDX-License-Identifier: AGPL-3.0-or-later
import ReplayKit
import SwiftUI
import UIKit

/// Invisible hit target that forwards taps to the system `RPSystemBroadcastPickerView`
/// (the only sanctioned way to start/stop a broadcast) so the app can draw its own shutter
/// underneath. Reports press state so the custom visual can give tactile feedback.
struct BroadcastPickerButton: UIViewRepresentable {
    /// Bundle id of the broadcast upload extension — preselects our extension in the picker.
    let extensionBundleID: String
    var accessibilityLabel: String
    /// Visual press-state feedback only; do not trigger broadcast start side effects here.
    var onPressChange: (Bool) -> Void = { _ in }
    /// Fires strictly on `.touchUpInside` so drag-off cancellations never arm broadcast start state.
    var onActivate: () -> Void = {}

    func makeUIView(context: Context) -> BroadcastPickerHostView {
        let view = BroadcastPickerHostView(frame: .zero)
        view.configure(
            extensionID: extensionBundleID,
            label: accessibilityLabel,
            onPressChange: onPressChange,
            onActivate: onActivate
        )
        return view
    }

    func updateUIView(_ uiView: BroadcastPickerHostView, context: Context) {
        uiView.configure(
            extensionID: extensionBundleID,
            label: accessibilityLabel,
            onPressChange: onPressChange,
            onActivate: onActivate
        )
    }
}

final class BroadcastPickerHostView: UIView {
    private let picker = RPSystemBroadcastPickerView(frame: .zero)
    private weak var wiredButton: UIButton?
    private var accessibilityText = ""
    private var onPressChange: ((Bool) -> Void)?
    private var onActivate: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        picker.showsMicrophoneButton = false
        picker.backgroundColor = .clear
        // Near-transparent but above UIKit's 0.01 hit-test threshold, so taps still land
        // on the system button while our SwiftUI shutter remains the only visible control.
        picker.alpha = 0.02
        addSubview(picker)
    }

    required init?(coder: NSCoder) { nil }

    func configure(
        extensionID: String,
        label: String,
        onPressChange: @escaping (Bool) -> Void,
        onActivate: @escaping () -> Void = {}
    ) {
        picker.preferredExtension = extensionID
        accessibilityText = label
        self.onPressChange = onPressChange
        self.onActivate = onActivate
        wiredButton?.accessibilityLabel = label
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        picker.frame = bounds
        picker.layoutIfNeeded()
        for button in picker.subviews.compactMap({ $0 as? UIButton }) {
            button.frame = picker.bounds
            wire(button)
        }
    }

    private func wire(_ button: UIButton) {
        guard wiredButton !== button else { return }
        wiredButton = button
        button.accessibilityLabel = accessibilityText
        button.addTarget(self, action: #selector(pressBegan), for: [.touchDown, .touchDragEnter])
        button.addTarget(
            self, action: #selector(pressEnded),
            for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit]
        )
        button.addTarget(self, action: #selector(activated), for: .touchUpInside)
    }

    @objc private func pressBegan() { onPressChange?(true) }
    @objc private func pressEnded() { onPressChange?(false) }
    @objc private func activated() { onActivate?() }
}
