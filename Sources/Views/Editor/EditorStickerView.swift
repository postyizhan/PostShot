// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Draggable, editable text sticker rendered in normalized (`0...1`) image coordinates.
/// Keeps its delete affordance in an overlay so sticker text never shifts horizontally between Edit and Preview.
struct DraggableStickerView: View {
    @Binding var sticker: TextSticker
    let canvasSize: CGSize
    let isInteractive: Bool
    let onTap: () -> Void
    let onDelete: () -> Void
    var onDragCommitted: (() -> Void)? = nil

    @GestureState private var dragTranslation: CGSize = .zero

    var body: some View {
        let w = max(1, canvasSize.width)
        let h = max(1, canvasSize.height)
        let fontSize = max(11, sticker.fontSizeFraction * w)
        let maxTextWidth = max(1, w * 0.92)
        let displayPos = TextSticker.clampedPosition(
            from: sticker.position,
            translation: dragTranslation,
            canvasSize: canvasSize
        )
        return Text(sticker.text)
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(sticker.color)
            .multilineTextAlignment(.center)
            .frame(maxWidth: maxTextWidth)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, sticker.hasBackground ? 12 : 6)
            .padding(.vertical, sticker.hasBackground ? 7 : 4)
            .background(stickerBackground)
            .shadow(color: Color.black.opacity(0.35), radius: 6, y: 2)
            .contentShape(Rectangle())
            .onTapGesture {
                if isInteractive { onTap() }
            }
            .overlay(alignment: .topTrailing) {
                if isInteractive {
                    deleteButton(fontSize: fontSize)
                }
            }
            .position(CGPoint(x: displayPos.x * w, y: displayPos.y * h))
            .allowsHitTesting(isInteractive)
            .highPriorityGesture(
                dragGesture,
                including: isInteractive ? .all : .none
            )
    }

    private func deleteButton(fontSize: CGFloat) -> some View {
        Button(action: onDelete) {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: max(14, fontSize * 0.9), weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(Color.white, Color.black.opacity(0.75))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: 16, y: -16)
        .accessibilityLabel("删除文字贴纸")
    }

    private var dragGesture: some Gesture {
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
                    onDragCommitted?()
                }
            }
    }

    @ViewBuilder
    private var stickerBackground: some View {
        if sticker.hasBackground {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.black.opacity(0.68))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.2), lineWidth: 1)
                )
        }
    }
}
