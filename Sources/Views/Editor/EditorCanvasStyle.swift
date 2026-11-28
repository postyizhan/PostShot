// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

/// iOS 16+ proportional rounded rectangle matching `MarkupExportRenderer` corner scaling.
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

    private var frameStrokeColor: Color {
        guard markup.beautifyFrame else { return Color.primary.opacity(0.06) }
        return (markup.beautifyShadow && isDarkBackdrop)
            ? Color.white.opacity(0.22)
            : Color.primary.opacity(0.18)
    }

    func body(content: Content) -> some View {
        let shape = ScaledCanvasRoundedRect(baseCornerRadius: markup.beautifyCornerRadius)
        let shadowAlpha: Double = markup.beautifyShadow ? (isDarkBackdrop ? 0.34 : 0.08) : 0
        content
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(frameStrokeColor, lineWidth: markup.beautifyFrame ? 2 : 0.75)
            }
            .shadow(
                color: Color.black.opacity(shadowAlpha),
                radius: markup.beautifyShadow ? 16 : 0,
                y: markup.beautifyShadow ? 4 : 0
            )
            .shadow(
                color: Color.black.opacity(markup.beautifyShadow ? 0.03 : 0),
                radius: markup.beautifyShadow ? 2 : 0,
                y: markup.beautifyShadow ? 1 : 0
            )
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
