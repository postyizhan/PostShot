// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Single freehand, shape, or manual-redaction stroke stored in normalized (`0...1`) image coordinates.
struct MarkupStroke: Identifiable, Equatable {
    let id = UUID()
    /// Normalized `(0...1)` points relative to the image bounds.
    var points: [CGPoint]
    var color: Color
    /// Stroke width as a fraction of the image width (reference width = 360pt).
    var lineWidthFraction: CGFloat
    var opacity: Double
    var brushStyle: DrawBrushStyle = .pen
    var redactStyle: ManualRedactStyle? = nil
}

/// Draggable text annotation stored in normalized (`0...1`) image coordinates.
struct TextSticker: Identifiable, Equatable {
    let id = UUID()
    var text: String
    /// Normalized `(0...1)` center position relative to the image bounds.
    var position: CGPoint
    var color: Color
    var hasBackground: Bool
    /// Font size as a fraction of the image width (reference width = 360pt).
    var fontSizeFraction: CGFloat

    /// Computes the clamped normalized `(0.04...0.96)` position after applying a drag translation.
    static func clampedPosition(
        from origin: CGPoint,
        translation: CGSize,
        canvasSize: CGSize
    ) -> CGPoint {
        let width = max(1, canvasSize.width)
        let height = max(1, canvasSize.height)
        let nx = origin.x + translation.width / width
        let ny = origin.y + translation.height / height
        return CGPoint(x: min(0.96, max(0.04, nx)), y: min(0.96, max(0.04, ny)))
    }
}

enum RedactMode: String, CaseIterable, Equatable {
    case auto, manual

    var title: String { self == .auto ? "自动打码" : "手动打码" }
}

enum ManualRedactStyle: String, CaseIterable, Equatable, Identifiable {
    case mosaic, blur, solid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .mosaic: return "马赛克"
        case .blur: return "模糊"
        case .solid: return "纯色"
        }
    }
}

enum DrawBrushStyle: String, CaseIterable, Equatable {
    case pen, highlighter, arrow, rect

    var title: String {
        switch self {
        case .pen: return "钢笔"
        case .highlighter: return "荧光笔"
        case .arrow: return "箭头"
        case .rect: return "方框"
        }
    }

    var systemImage: String {
        switch self {
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .arrow: return "arrow.up.right"
        case .rect: return "rectangle"
        }
    }
}

/// Saved beautify appearance parameters shared between the editor and `AppSettings`.
struct EditorBeautifyPreferences: Equatable, Sendable {
    var cornerRadius: CGFloat
    var shadow: Bool
    var frame: Bool
    var background: EditorMarkupState.BeautifyBackground

    static let appleCornerRadius: CGFloat = 20

    static let defaultPreset = EditorBeautifyPreferences(
        cornerRadius: 0,
        shadow: false,
        frame: false,
        background: .auto
    )
    static let original = EditorBeautifyPreferences(
        cornerRadius: 0,
        shadow: false,
        frame: false,
        background: .auto
    )
    static let polished = EditorBeautifyPreferences(
        cornerRadius: appleCornerRadius,
        shadow: true,
        frame: true,
        background: .dark
    )

    var isOriginal: Bool { cornerRadius == 0 && !shadow && !frame }
}

/// Secondary mode selector for the Beautify editor dock (`原图 | 质感 | 自定义`).
enum BeautifyPresetMode: String, CaseIterable, Identifiable, Sendable {
    case original, polished, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .original: return "原图"
        case .polished: return "质感"
        case .custom: return "自定义"
        }
    }

    var systemImage: String {
        switch self {
        case .original: return "photo"
        case .polished: return "sparkles"
        case .custom: return "slider.horizontal.3"
        }
    }

    static func matching(_ preferences: EditorBeautifyPreferences) -> BeautifyPresetMode {
        if preferences.isOriginal { return .original }
        if preferences == .polished { return .polished }
        return .custom
    }
}

/// Non-destructive markup, redaction, and beautify parameters for the editor.
struct EditorMarkupState: Equatable {
    enum AnnotationKind: Equatable { case stroke, sticker }

    enum BeautifyBackground: String, CaseIterable, Equatable, Identifiable, Sendable {
        case auto, light, dark

        var id: String { rawValue }
        var title: String {
            switch self {
            case .auto: return "自动"
            case .light: return "浅色"
            case .dark: return "深色"
            }
        }
    }

    static let referenceWidth: CGFloat = 360

    var strokes: [MarkupStroke] = []
    var stickers: [TextSticker] = []
    var redactMode: RedactMode = .manual
    var autoRedactTargets: Set<AutoRedactCategory> = Set(AutoRedactCategory.allCases)
    var autoRedactRegions: [AutoRedactRegion] = []
    var autoRedactStyle: ManualRedactStyle = .mosaic
    var manualRedactStyle: ManualRedactStyle = .mosaic
    var brushStyle: DrawBrushStyle = .pen
    var brushColor: Color = .red
    var brushWidth: CGFloat = 5
    var textColor: Color = .white
    var textHasBackground: Bool = true
    var beautifyCornerRadius: CGFloat = 0
    var beautifyShadow: Bool = false
    var beautifyFrame: Bool = false
    var beautifyBackground: BeautifyBackground = .auto

    private var history: [AnnotationKind] = []

    var hasActiveAnnotations: Bool {
        !strokes.isEmpty || !stickers.isEmpty || autoRedactRegions.contains(where: \.isEnabled)
    }

    var beautifyPreferences: EditorBeautifyPreferences {
        EditorBeautifyPreferences(
            cornerRadius: beautifyCornerRadius,
            shadow: beautifyShadow,
            frame: beautifyFrame,
            background: beautifyBackground
        )
    }

    mutating func applyBeautify(_ preferences: EditorBeautifyPreferences) {
        beautifyCornerRadius = max(0, preferences.cornerRadius)
        beautifyShadow = preferences.shadow
        beautifyFrame = preferences.frame
        beautifyBackground = preferences.background
    }

    /// Computes the corner radius scaled to `canvasSize` relative to `referenceWidth` (360pt),
    /// clamped to 45% of the shorter edge to match `MarkupExportRenderer`.
    static func scaledCornerRadius(_ baseRadius: CGFloat, for canvasSize: CGSize) -> CGFloat {
        guard baseRadius > 0, canvasSize.width > 0, canvasSize.height > 0 else { return 0 }
        let scale = canvasSize.width / referenceWidth
        return min(min(canvasSize.width, canvasSize.height) * 0.45, baseRadius * scale)
    }

    func hasMarkupChanges(comparedTo other: EditorMarkupState) -> Bool {
        let enabledRegions = autoRedactRegions.filter(\.isEnabled)
        let otherEnabled = other.autoRedactRegions.filter(\.isEnabled)
        let autoStyleDirty = !enabledRegions.isEmpty && autoRedactStyle != other.autoRedactStyle
        return strokes != other.strokes
            || stickers != other.stickers
            || enabledRegions != otherEnabled
            || autoStyleDirty
    }

    func hasBeautifyChanges(comparedTo other: EditorMarkupState) -> Bool {
        let shadowStyleChanged = (beautifyShadow || other.beautifyShadow)
            && beautifyBackground != other.beautifyBackground
        return beautifyCornerRadius != other.beautifyCornerRadius
            || beautifyShadow != other.beautifyShadow
            || beautifyFrame != other.beautifyFrame
            || shadowStyleChanged
    }

    mutating func clearAnnotations() {
        strokes.removeAll()
        stickers.removeAll()
        autoRedactRegions.removeAll()
        history.removeAll()
    }

    /// Remaps normalized top-down (`0...1`) annotations after vertical output cropping changes.
    mutating func remapVertically(oldHeight: Int, newHeight: Int, deltaTopPixels: Int) {
        guard oldHeight > 0, newHeight > 0 else { return }
        if oldHeight == newHeight && deltaTopPixels == 0 { return }
        let oldH = CGFloat(oldHeight)
        let newH = CGFloat(newHeight)
        let shift = CGFloat(deltaTopPixels)
        let remapY: (CGFloat) -> CGFloat = { y in (y * oldH + shift) / newH }

        strokes = strokes.compactMap { stroke in
            let remappedYs = stroke.points.map { remapY($0.y) }
            guard remappedYs.contains(where: { (0...1).contains($0) }) else { return nil }
            var updated = stroke
            updated.points = zip(stroke.points, remappedYs).map { point, ny in
                CGPoint(x: point.x, y: min(1, max(0, ny)))
            }
            return updated
        }
        stickers = stickers.compactMap { sticker in
            let ny = remapY(sticker.position.y)
            guard ny >= -0.05 && ny <= 1.05 else { return nil }
            var updated = sticker
            updated.position.y = min(1, max(0, ny))
            return updated
        }
        autoRedactRegions = autoRedactRegions.compactMap { region in
            let r = region.normalizedRect
            let top = max(0, min(1, remapY(r.minY)))
            let bottom = max(0, min(1, remapY(r.maxY)))
            let height = bottom - top
            guard height > 0.002 else { return nil }
            let newRect = CGRect(x: r.minX, y: top, width: r.width, height: height)
            return AutoRedactRegion(
                id: region.id,
                category: region.category,
                normalizedRect: newRect,
                isEnabled: region.isEnabled,
                matchedText: region.matchedText
            )
        }
    }

    mutating func appendStroke(_ stroke: MarkupStroke) {
        strokes.append(stroke)
        history.append(.stroke)
    }

    mutating func undoLast() {
        while let last = history.popLast() {
            if last == .stroke, !strokes.isEmpty {
                strokes.removeLast()
                return
            }
            if last == .sticker, !stickers.isEmpty {
                stickers.removeLast()
                return
            }
        }
        if !strokes.isEmpty { strokes.removeLast() } else if !stickers.isEmpty { stickers.removeLast() }
    }

    mutating func addSticker(text: String, normalizedCenter: CGPoint) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let clamped = CGPoint(
            x: min(0.94, max(0.06, normalizedCenter.x)),
            y: min(0.94, max(0.06, normalizedCenter.y))
        )
        let sticker = TextSticker(
            text: trimmed,
            position: clamped,
            color: textColor,
            hasBackground: textHasBackground,
            fontSizeFraction: 16.0 / Self.referenceWidth
        )
        stickers.append(sticker)
        history.append(.sticker)
    }

    mutating func updateSticker(id: UUID, text: String, color: Color, hasBackground: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = stickers.firstIndex(where: { $0.id == id }) else { return }
        stickers[index].text = trimmed
        stickers[index].color = color
        stickers[index].hasBackground = hasBackground
    }
}
