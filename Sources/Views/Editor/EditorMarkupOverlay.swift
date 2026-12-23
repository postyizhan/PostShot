// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Interactive overlay bound directly to the stitched image in normalized (`0...1`) coordinates.
struct EditorMarkupOverlay: View {
    let activeTool: EditorTool?
    var isInteractive: Bool = true
    var cancelToken: Int = 0
    var mosaicPreviewImage: UIImage? = nil
    var blurPreviewImage: UIImage? = nil
    @Binding var markup: EditorMarkupState
    var onTapSticker: ((TextSticker) -> Void)? = nil

    @State private var activeStroke: MarkupStroke?

    private var isDrawingToolActive: Bool {
        isInteractive && (activeTool == .draw || (activeTool == .redact && markup.redactMode == .manual))
    }

    private var showAutoRedactCandidates: Bool {
        isInteractive && activeTool == .redact && markup.redactMode == .auto
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                strokeCanvas
                MarkupGestureCaptureView(
                    isEnabled: isDrawingToolActive,
                    onBegan: { activeStroke = makeInitialStroke(at: $0) },
                    onChanged: { activeStroke?.points.append($0) },
                    onEnded: {
                        if let finished = activeStroke, !finished.points.isEmpty {
                            markup.appendStroke(finished)
                        }
                        activeStroke = nil
                    },
                    onCancelled: { activeStroke = nil }
                )
                if showAutoRedactCandidates {
                    ForEach($markup.autoRedactRegions) { $region in
                        AutoRedactCandidateBoxView(region: $region, canvasSize: geo.size)
                    }
                }
                ForEach($markup.stickers) { $sticker in
                    DraggableStickerView(
                        sticker: $sticker,
                        canvasSize: geo.size,
                        isInteractive: isInteractive,
                        onTap: { onTapSticker?(sticker) },
                        onDelete: { markup.stickers.removeAll { $0.id == sticker.id } }
                    )
                }
            }
            .coordinateSpace(name: "EditorMarkupOverlaySpace")
            .onChange(of: cancelToken) { activeStroke = nil }
        }
    }

    private var strokeCanvas: some View {
        Canvas { context, size in
            for region in markup.autoRedactRegions where region.isEnabled {
                drawAutoRedactRegion(region, style: markup.autoRedactStyle, size: size, in: &context)
            }
            for stroke in markup.strokes where stroke.redactStyle != nil {
                drawStroke(stroke, size: size, in: &context)
            }
            if let current = activeStroke, current.redactStyle != nil {
                drawStroke(current, size: size, in: &context)
            }
            for stroke in markup.strokes where stroke.redactStyle == nil {
                drawStroke(stroke, size: size, in: &context)
            }
            if let current = activeStroke, current.redactStyle == nil {
                drawStroke(current, size: size, in: &context)
            }
        }
        .allowsHitTesting(false)
    }

    private func makeInitialStroke(at point: CGPoint) -> MarkupStroke {
        let ref = EditorMarkupState.referenceWidth
        if activeTool == .redact {
            return MarkupStroke(
                points: [point],
                color: Color(white: 0.10),
                lineWidthFraction: 22 / ref,
                opacity: 1.0,
                brushStyle: .pen,
                redactStyle: markup.manualRedactStyle
            )
        }
        let isHighlighter = markup.brushStyle == .highlighter
        let widthPt = isHighlighter ? max(14, markup.brushWidth * 2.4) : markup.brushWidth
        return MarkupStroke(
            points: [point],
            color: markup.brushColor,
            lineWidthFraction: widthPt / ref,
            opacity: isHighlighter ? 0.38 : 1.0,
            brushStyle: markup.brushStyle
        )
    }
}

// MARK: - Canvas Drawing Helpers

private extension EditorMarkupOverlay {
    func denormalize(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: point.y * size.height)
    }

    func drawAutoRedactRegion(
        _ region: AutoRedactRegion,
        style: ManualRedactStyle,
        size: CGSize,
        in context: inout GraphicsContext
    ) {
        let r = region.normalizedRect
        let rect = CGRect(
            x: r.minX * size.width,
            y: r.minY * size.height,
            width: max(2, r.width * size.width),
            height: max(2, r.height * size.height)
        )
        let cornerRadius = max(3, min(rect.width, rect.height) * 0.14)
        drawRedactedPath(Path(roundedRect: rect, cornerRadius: cornerRadius), style: style, size: size, in: &context)
    }

    func drawStroke(_ stroke: MarkupStroke, size: CGSize, in context: inout GraphicsContext) {
        let pts = stroke.points.map { denormalize($0, in: size) }
        guard let first = pts.first else { return }
        let lineWidth = max(1.5, stroke.lineWidthFraction * max(1, size.width))
        if let redactStyle = stroke.redactStyle {
            let cgPath = RedactImageProcessor.strokePath(for: pts, lineWidth: lineWidth)
            drawRedactedPath(Path(cgPath), style: redactStyle, size: size, in: &context)
            return
        }
        switch stroke.brushStyle {
        case .pen, .highlighter: drawFreehand(pts, start: first, lineWidth: lineWidth, stroke: stroke, in: &context)
        case .arrow: drawArrow(pts, start: first, lineWidth: lineWidth, stroke: stroke, in: &context)
        case .rect: drawRect(pts, start: first, lineWidth: lineWidth, stroke: stroke, in: &context)
        }
    }

    func drawRedactedPath(
        _ path: Path,
        style: ManualRedactStyle,
        size: CGSize,
        in context: inout GraphicsContext
    ) {
        let canvasRect = CGRect(origin: .zero, size: size)
        switch style {
        case .solid:
            context.fill(path, with: .color(Color(white: 0.10)))
        case .mosaic:
            if let mosaicPreviewImage {
                context.drawLayer { layer in
                    layer.clip(to: path)
                    layer.draw(Image(uiImage: mosaicPreviewImage), in: canvasRect)
                }
            } else {
                drawCheckerboardFallback(clippedTo: path, size: size, in: &context)
            }
        case .blur:
            if let blurPreviewImage {
                context.drawLayer { layer in
                    layer.clip(to: path)
                    layer.draw(Image(uiImage: blurPreviewImage), in: canvasRect)
                }
            } else {
                context.fill(path, with: .color(Color(white: 0.85, opacity: 0.55)))
            }
        }
    }

    private static let checkerboardTile: UIImage? = {
        let cellPx = 16
        let side = cellPx * 2
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let light: CGFloat = 0.72
        let dark: CGFloat = 0.36
        ctx.setFillColor(red: light, green: light, blue: light, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: cellPx, height: cellPx))
        ctx.fill(CGRect(x: cellPx, y: cellPx, width: cellPx, height: cellPx))
        ctx.setFillColor(red: dark, green: dark, blue: dark, alpha: 1)
        ctx.fill(CGRect(x: cellPx, y: 0, width: cellPx, height: cellPx))
        ctx.fill(CGRect(x: 0, y: cellPx, width: cellPx, height: cellPx))
        return ctx.makeImage().map { UIImage(cgImage: $0, scale: 1, orientation: .up) }
    }()

    func drawCheckerboardFallback(clippedTo path: Path, size: CGSize, in context: inout GraphicsContext) {
        let bounds = path.boundingRect
        guard !bounds.isNull, !bounds.isEmpty,
              bounds.minX.isFinite, bounds.maxX.isFinite,
              bounds.minY.isFinite, bounds.maxY.isFinite else { return }
        let cell = max(4, size.width * 0.018)
        guard cell.isFinite, cell > 0, let tile = Self.checkerboardTile else {
            context.fill(path, with: .color(Color(white: 0.54)))
            return
        }
        let shading = GraphicsContext.Shading.tiledImage(
            Image(uiImage: tile),
            origin: .zero,
            sourceRect: CGRect(x: 0, y: 0, width: 1, height: 1),
            scale: cell / 16.0
        )
        context.fill(path, with: shading)
    }

    func drawFreehand(
        _ points: [CGPoint], start: CGPoint, lineWidth: CGFloat, stroke: MarkupStroke, in context: inout GraphicsContext
    ) {
        var path = Path()
        path.move(to: start)
        if points.count == 1 { path.addLine(to: CGPoint(x: start.x + 0.5, y: start.y + 0.5)) }
        else { for point in points.dropFirst() { path.addLine(to: point) } }
        let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        context.stroke(path, with: .color(stroke.color.opacity(stroke.opacity)), style: style)
    }

    func drawArrow(
        _ points: [CGPoint], start: CGPoint, lineWidth: CGFloat, stroke: MarkupStroke, in context: inout GraphicsContext
    ) {
        let end = points.last ?? start
        var path = Path()
        path.move(to: start); path.addLine(to: end)
        let angle = atan2(end.y - start.y, end.x - start.x)
        let head = max(12, lineWidth * 3), spread: CGFloat = .pi / 6
        path.move(to: CGPoint(x: end.x - head * cos(angle - spread), y: end.y - head * sin(angle - spread)))
        path.addLine(to: end)
        path.addLine(to: CGPoint(x: end.x - head * cos(angle + spread), y: end.y - head * sin(angle + spread)))
        let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        context.stroke(path, with: .color(stroke.color.opacity(stroke.opacity)), style: style)
    }

    func drawRect(
        _ points: [CGPoint], start: CGPoint, lineWidth: CGFloat, stroke: MarkupStroke, in context: inout GraphicsContext
    ) {
        let end = points.last ?? start
        let rect = CGRect(
            x: min(start.x, end.x), y: min(start.y, end.y),
            width: max(2, abs(end.x - start.x)), height: max(2, abs(end.y - start.y))
        )
        let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        context.stroke(Path(roundedRect: rect, cornerRadius: 4), with: .color(stroke.color.opacity(stroke.opacity)), style: style)
    }
}

// MARK: - Subviews

private struct AutoRedactCandidateBoxView: View {
    @Binding var region: AutoRedactRegion
    let canvasSize: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let r = region.normalizedRect
        let boxW = max(12, r.width * canvasSize.width)
        let boxH = max(12, r.height * canvasSize.height)
        let centerX = (r.minX + r.width * 0.5) * canvasSize.width
        let centerY = (r.minY + r.height * 0.5) * canvasSize.height
        let radius = max(3, min(boxW, boxH) * 0.14)
        let nearTopEdge = r.minY * canvasSize.height < 14

        Button {
            withAnimation(AppleMotion.animation(AppleMotion.snappy, reduceMotion: reduceMotion)) {
                region.isEnabled.toggle()
            }
        } label: {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        region.isEnabled ? Color.accentColor : Color.secondary.opacity(0.65),
                        style: region.isEnabled
                            ? StrokeStyle(lineWidth: 1.5)
                            : StrokeStyle(lineWidth: 1.2, dash: [4, 3])
                    )
                    .frame(width: boxW, height: boxH)

                categoryPill
                    .offset(x: 2, y: nearTopEdge ? 2 : -11)
            }
            .frame(width: max(36, boxW), height: max(36, boxH))
            .contentShape(Rectangle())
        }
        .buttonStyle(AppleTactileButtonStyle())
        .sensoryFeedback(.selection, trigger: region.isEnabled)
        .position(x: centerX, y: centerY)
        .accessibilityLabel("\(region.category.title)敏感区域")
        .accessibilityValue(region.isEnabled ? "已打码" : "未打码")
    }

    private var categoryPill: some View {
        HStack(spacing: 2.5) {
            if !region.isEnabled {
                Image(systemName: "plus")
                    .font(.system(size: 7.5, weight: .bold))
            }
            Text(region.category.title)
                .font(.system(size: 9, weight: .semibold))
                .lineLimit(1)
            if region.isEnabled {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
            }
        }
        .foregroundStyle(region.isEnabled ? Color.white : Color.secondary)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(
            region.isEnabled ? Color.accentColor : Color(.systemBackground).opacity(0.88),
            in: Capsule()
        )
        .overlay(
            Capsule().strokeBorder(region.isEnabled ? Color.clear : Color.secondary.opacity(0.45), lineWidth: 0.75)
        )
    }
}

private struct DraggableStickerView: View {
    @Binding var sticker: TextSticker
    let canvasSize: CGSize
    let isInteractive: Bool
    let onTap: () -> Void
    let onDelete: () -> Void

    @GestureState private var dragTranslation: CGSize = .zero

    var body: some View {
        let w = max(1, canvasSize.width), h = max(1, canvasSize.height)
        let fontSize = max(11, sticker.fontSizeFraction * w)
        let displayPos = TextSticker.clampedPosition(
            from: sticker.position,
            translation: dragTranslation,
            canvasSize: canvasSize
        )
        return HStack(spacing: 6) {
            Text(sticker.text)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(sticker.color)
                .contentShape(Rectangle())
                .onTapGesture {
                    if isInteractive { onTap() }
                }
            if isInteractive {
                Button(action: onDelete) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: max(12, fontSize * 0.85), weight: .semibold))
                        .foregroundStyle(sticker.hasBackground ? sticker.color.opacity(0.85) : Color.primary.opacity(0.75))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除文字贴纸")
            }
        }
        .padding(.horizontal, sticker.hasBackground ? 12 : 6)
        .padding(.vertical, sticker.hasBackground ? 7 : 4)
        .background(stickerBackground)
        .shadow(color: Color.black.opacity(0.35), radius: 6, y: 2)
        .position(CGPoint(x: displayPos.x * w, y: displayPos.y * h))
        .allowsHitTesting(isInteractive)
        .highPriorityGesture(
            DragGesture(coordinateSpace: .named("EditorMarkupOverlaySpace"))
                .updating($dragTranslation) { value, state, _ in
                    state = value.translation
                }
                .onEnded { value in
                    let finalPos = TextSticker.clampedPosition(
                        from: sticker.position,
                        translation: value.translation,
                        canvasSize: canvasSize
                    )
                    if finalPos != sticker.position {
                        sticker.position = finalPos
                    }
                },
            including: isInteractive ? .all : .none
        )
    }

    @ViewBuilder
    private var stickerBackground: some View {
        if sticker.hasBackground {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.black.opacity(0.68))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
        }
    }
}
