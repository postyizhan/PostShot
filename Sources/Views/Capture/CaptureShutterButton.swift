// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Camera-style shutter: an ink ring around a core that morphs from a filled circle (idle)
/// into a rounded stop square (broadcast active), shows countdown digits, or a spinner while
/// frames are prepared. The transparent system broadcast picker sits on top to receive taps.
struct CaptureShutterButton: View {
    let style: CaptureShutterStyle
    let tint: Color
    let breathing: Bool
    let extensionBundleID: String
    let isEnabled: Bool
    var onShutterPressed: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPressed = false
    @State private var breathe = false

    private let diameter: CGFloat = 120
    private let haloInset: CGFloat = 32

    var body: some View {
        ZStack {
            breathingHalo
            Circle()
                .strokeBorder(DesignTokens.ink.opacity(isEnabled ? 0.9 : 0.2), lineWidth: 5)
                .frame(width: diameter, height: diameter)
            core
                .scaleEffect(isPressed ? 0.9 : 1)
            BroadcastPickerButton(
                extensionBundleID: extensionBundleID,
                accessibilityLabel: canStartBroadcast ? "开始录屏" : "停止录屏",
                onPressChange: { pressed in
                    isPressed = pressed
                    if pressed && canStartBroadcast {
                        onShutterPressed()
                    }
                },
                onActivate: {
                    if canStartBroadcast {
                        onShutterPressed()
                    }
                }
            )
            .frame(width: diameter, height: diameter)
            .clipShape(Circle())
            .contentShape(Circle())
            .allowsHitTesting(isEnabled)
        }
        .frame(width: diameter + haloInset, height: diameter + haloInset)
        .appleAnimation(AppleMotion.smooth, value: style)
        .appleAnimation(AppleMotion.snappy, value: isPressed)
        .onAppear(perform: updateBreathing)
        .onChange(of: breathing) { updateBreathing() }
        .onChange(of: reduceMotion) { updateBreathing() }
    }

    private var breathingHalo: some View {
        Circle()
            .fill(tint.opacity(0.14))
            .frame(width: diameter + haloInset, height: diameter + haloInset)
            .scaleEffect(breathe ? 1.0 : 0.86)
            .opacity(breathing ? 1 : 0)
            .animation(
                breathe ? .easeInOut(duration: 1.2).repeatForever(autoreverses: true) : AppleMotion.gentle,
                value: breathe
            )
            .allowsHitTesting(false)
    }

    private var core: some View {
        let size = coreSize
        return ZStack {
            RoundedRectangle(cornerRadius: coreCornerRadius, style: .continuous)
                .fill(coreFill)
                .frame(width: size, height: size)
                .opacity(style == .processing ? 0 : 1)
            if case .countdown(let seconds) = style {
                Text("\(seconds)")
                    .font(.system(size: 40, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .contentTransition(.numericText())
                    .accessibilityHidden(true)
            }
            if style == .processing {
                ProgressView().controlSize(.large)
            }
        }
        .allowsHitTesting(false)
    }

    private var coreSize: CGFloat {
        switch style {
        case .stop: return 44
        default: return 92
        }
    }

    private var coreCornerRadius: CGFloat { style == .stop ? 10 : 46 }

    private var canStartBroadcast: Bool { style == .idle || style == .starting }

    private var coreFill: Color {
        switch style {
        case .idle: return isEnabled ? DesignTokens.ink : DesignTokens.ink.opacity(0.25)
        case .starting, .stop, .countdown: return tint
        case .processing: return .clear
        }
    }

    private func updateBreathing() {
        breathe = breathing && !reduceMotion
    }
}
