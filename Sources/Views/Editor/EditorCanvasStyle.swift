// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

/// Proportional rounded rectangle matching `MarkupExportRenderer` corner scaling.
struct ScaledCanvasRoundedRect: InsettableShape {
    var baseCornerRadius: CGFloat
    var topCorners: Bool = true
    var bottomCorners: Bool = true
    var referenceCanvasSize: CGSize? = nil
    var insetAmount: CGFloat = 0

    var animatableData: CGFloat {
        get { baseCornerRadius }
        set { baseCornerRadius = newValue }
    }

    func inset(by amount: CGFloat) -> ScaledCanvasRoundedRect {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let insetRect = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard insetRect.width > 0, insetRect.height > 0 else { return Path() }

        let targetSize = referenceCanvasSize ?? rect.size
        let rawRadius = EditorMarkupState.scaledCornerRadius(baseCornerRadius, for: targetSize)
        let maxHeightRadius = (topCorners && bottomCorners) ? insetRect.height * 0.5 : insetRect.height
        let radius = min(min(insetRect.width * 0.5, maxHeightRadius), max(0, rawRadius - insetAmount))

        guard radius > 0, topCorners || bottomCorners else {
            return Path(insetRect)
        }
        if topCorners && bottomCorners {
            return Path(UIBezierPath(roundedRect: insetRect, cornerRadius: radius).cgPath)
        }
        var corners: UIRectCorner = []
        if topCorners { corners.formUnion([.topLeft, .topRight]) }
        if bottomCorners { corners.formUnion([.bottomLeft, .bottomRight]) }
        let bezier = UIBezierPath(
            roundedRect: insetRect,
            byRoundingCorners: corners,
            cornerRadii: CGSize(width: radius, height: radius)
        )
        return Path(bezier.cgPath)
    }
}

/// Applies unified Beautify corner radius, border hairline/frame, and shadow to editor image canvases.
struct EditorCanvasBeautifyModifier: ViewModifier {
    let markup: EditorMarkupState
    @Environment(\.colorScheme) private var colorScheme

    private var isDarkBackdrop: Bool {
        markup.beautifyBackground == .dark || (markup.beautifyBackground == .auto && colorScheme == .dark)
    }

    private var isOriginal: Bool { markup.beautifyPreferences.isOriginal }

    private var frameStrokeColor: Color {
        if isOriginal {
            return colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
        }
        guard markup.beautifyFrame else {
            return colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08)
        }
        return (markup.beautifyShadow && isDarkBackdrop)
            ? Color.white.opacity(0.22)
            : Color.primary.opacity(0.18)
    }

    private var primaryShadowColor: Color {
        if isOriginal {
            return Color.black.opacity(colorScheme == .dark ? 0.42 : 0.14)
        }
        if markup.beautifyShadow {
            return Color.black.opacity(isDarkBackdrop ? 0.36 : 0.12)
        }
        return Color.black.opacity(colorScheme == .dark ? 0.30 : 0.10)
    }

    private var primaryShadowRadius: CGFloat {
        (isOriginal || markup.beautifyShadow) ? 18 : 12
    }

    private var primaryShadowY: CGFloat {
        (isOriginal || markup.beautifyShadow) ? 6 : 4
    }

    private var contactShadowColor: Color {
        if isOriginal {
            return Color.black.opacity(colorScheme == .dark ? 0.22 : 0.05)
        }
        return Color.black.opacity(markup.beautifyShadow ? 0.06 : 0.03)
    }

    func body(content: Content) -> some View {
        let shape = ScaledCanvasRoundedRect(baseCornerRadius: isOriginal ? 0 : markup.beautifyCornerRadius)
        content
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(frameStrokeColor, lineWidth: (!isOriginal && markup.beautifyFrame) ? 2 : 1)
            }
            .shadow(color: primaryShadowColor, radius: primaryShadowRadius, y: primaryShadowY)
            .shadow(color: contactShadowColor, radius: 2, y: 1)
            .appleAnimation(AppleMotion.snappy, value: markup.beautifyCornerRadius)
            .appleAnimation(AppleMotion.snappy, value: markup.beautifyShadow)
            .appleAnimation(AppleMotion.snappy, value: markup.beautifyFrame)
            .appleAnimation(AppleMotion.snappy, value: markup.beautifyBackground)
    }
}

extension View {
    /// Applies unified Beautify corner radius, frame, and shadow matching `MarkupExportRenderer`.
    func editorCanvasBeautify(_ markup: EditorMarkupState) -> some View {
        modifier(EditorCanvasBeautifyModifier(markup: markup))
    }
}

enum EditorDisplayImageRenderer {
    /// Produces a memory-bounded `UIImage` (max edge 12,000 px) for smooth SwiftUI canvas display.
    nonisolated static func makeDisplayImage(for cgImage: CGImage) async -> UIImage {
        await Task.detached(priority: .userInitiated) {
            let maxEdge = max(cgImage.width, cgImage.height)
            guard maxEdge > 12_000 else { return UIImage(cgImage: cgImage) }
            let ratio = 12_000 / CGFloat(maxEdge)
            let w = max(1, Int((CGFloat(cgImage.width) * ratio).rounded()))
            let h = max(1, Int((CGFloat(cgImage.height) * ratio).rounded()))
            let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return UIImage(cgImage: cgImage) }
            ctx.interpolationQuality = .medium
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return ctx.makeImage().map(UIImage.init(cgImage:)) ?? UIImage(cgImage: cgImage)
        }.value
    }
}
