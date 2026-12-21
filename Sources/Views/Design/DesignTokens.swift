// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

/// Shared Apple-aligned monochrome visual constants for PostShot.
/// Defined directly with semantic UIKit colors without requiring asset catalog colors.
enum DesignTokens {
    /// Adaptive primary monochrome ink (black in Light, white in Dark).
    static let ink = Color(UIColor.label)

    /// Pressed monochrome ink shade for tactile feedback.
    static let inkPressed = Color(UIColor {
        $0.userInterfaceStyle == .dark
            ? UIColor(white: 0.84, alpha: 1)
            : UIColor(white: 0.22, alpha: 1)
    })

    /// Contrasting foreground placed on filled `ink` surfaces (white in Light, black in Dark).
    static let onInk = Color(UIColor.systemBackground)

    /// Subtle monochrome fill for secondary pills and resting surfaces.
    static let inkSubtle = Color(UIColor.secondarySystemFill)

    /// Native iOS toggle switch green.
    static let toggleTint = Color(UIColor.systemGreen)

    /// Highlight color for stitch seam inspection indicators.
    static let seamWarning = Color.orange

    /// Semantic confirmation tint.
    static let success = Color(UIColor.systemGreen)

    static let cardCornerRadius: CGFloat = 20
}

/// Standardized Apple-style spring and easing curves.
enum AppleMotion {
    /// Critically damped snappy spring with zero overshoot for UI switches and state toggles.
    static let snappy: Animation = .spring(response: 0.30, dampingFraction: 1.0)
    /// Critically damped smooth spring for layout and panel transitions.
    static let smooth: Animation = .spring(response: 0.40, dampingFraction: 1.0)
    /// Slightly underdamped spring reserved for gesture and flick momentum release.
    static let momentum: Animation = .spring(response: 0.36, dampingFraction: 0.82)
    static let gentle: Animation = .easeInOut(duration: 0.22)

    /// Returns a subtle fade when Reduce Motion is enabled so transitions settle gently without snapping.
    static func animation(_ base: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? .easeInOut(duration: 0.18) : base
    }
}

private struct ReduceMotionAnimationModifier<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation
    let value: Value

    func body(content: Content) -> some View {
        content.animation(AppleMotion.animation(animation, reduceMotion: reduceMotion), value: value)
    }
}

extension View {
    /// Applies `AppleMotion` animations while honoring the user's Reduce Motion preference.
    func appleAnimation<Value: Equatable>(_ animation: Animation, value: Value) -> some View {
        modifier(ReduceMotionAnimationModifier(animation: animation, value: value))
    }
}
