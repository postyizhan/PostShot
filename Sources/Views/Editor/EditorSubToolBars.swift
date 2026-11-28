// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Adaptive horizontal Liquid Glass container for editor contextual sub-tool bars.
struct DockAdaptiveGlassContainer<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            rowContent
            ScrollView(.horizontal, showsIndicators: false) { rowContent }
        }
        .frame(minHeight: 44)
        .clipShape(Capsule())
        .liquidGlass(in: Capsule(), interactive: true)
    }

    private var rowContent: some View {
        HStack(spacing: 8) { content() }
            .padding(.horizontal, 10)
    }
}

/// Contextual Liquid Glass mode pill (`无眉头 | 仅标题栏 | 完整顶部` or `隐藏底栏 | 保留底栏`).
struct CropModeGlassPill<Value: Hashable>: View {
    @Binding var selection: Value
    let segments: [(value: Value, title: String)]
    var isDisabled: Bool = false

    @Namespace private var pillNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(segments, id: \.value) { segment in
                let isSelected = selection == segment.value
                Button {
                    withAnimation(AppleMotion.animation(AppleMotion.snappy, reduceMotion: reduceMotion)) {
                        selection = segment.value
                    }
                } label: {
                    Text(segment.title)
                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background {
                            if isSelected {
                                Capsule().fill(Color.primary.opacity(0.10))
                                    .matchedGeometryEffect(id: "cropModeActivePill", in: pillNamespace)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(AppleTactileButtonStyle())
            }
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 44)
        .liquidGlass(in: Capsule(), interactive: true)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.55 : 1)
    }
}

// MARK: - Markup & Beautify Sub-Bars

struct RedactSubBar: View {
    @Binding var markup: EditorMarkupState
    private let autoTargets = ["头像", "昵称", "手机号", "金额"]

    var body: some View {
        HStack(spacing: 6) {
            RedactModeToggle(selection: $markup.redactMode)
            Menu { redactMenuContent } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 34, height: 34)
                    .background(Color.primary.opacity(0.08), in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Circle())
            }
            .accessibilityLabel("打码选项")

            Text(markup.redactMode == .auto ? "\(markup.autoRedactTargets.count)项" : markup.manualRedactStyle.title)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(markup.redactMode == .auto ? Color.primary : Color.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(markup.redactMode == .auto ? 0.10 : 0.08), in: Capsule())
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var redactMenuContent: some View {
        if markup.redactMode == .auto {
            ForEach(autoTargets, id: \.self) { target in
                Button { toggleAutoTarget(target) } label: {
                    if markup.autoRedactTargets.contains(target) {
                        Label(target, systemImage: "checkmark")
                    } else { Text(target) }
                }
            }
        } else {
            ForEach(ManualRedactStyle.allCases, id: \.self) { style in
                Button { markup.manualRedactStyle = style } label: {
                    if markup.manualRedactStyle == style {
                        Label(style.title, systemImage: "checkmark")
                    } else { Text(style.title) }
                }
            }
        }
    }

    private func toggleAutoTarget(_ target: String) {
        if markup.autoRedactTargets.contains(target) { markup.autoRedactTargets.remove(target) }
        else { markup.autoRedactTargets.insert(target) }
    }
}

private struct RedactModeToggle: View {
    @Binding var selection: RedactMode

    var body: some View {
        HStack(spacing: 2) {
            modeButton(.auto, title: "自动")
            modeButton(.manual, title: "手动")
        }
        .padding(3)
        .background(Color.primary.opacity(0.08), in: Capsule())
    }

    private func modeButton(_ mode: RedactMode, title: String) -> some View {
        let isSelected = selection == mode
        return Button { selection = mode } label: {
            Text(title).font(.caption.weight(.semibold)).lineLimit(1)
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(isSelected ? Color.primary.opacity(0.12) : Color.clear, in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Capsule())
        }
        .buttonStyle(AppleTactileButtonStyle())
    }
}

struct TextSubBar: View {
    @Binding var markup: EditorMarkupState
    let onAddTextSticker: () -> Void
    private let swatches: [Color] = [.white, .black, .blue, .red, .yellow]

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onAddTextSticker) {
                Text("+ 文字")
                    .font(.caption.weight(.semibold)).foregroundStyle(.primary)
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Color.primary.opacity(0.10), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Capsule())
                    .lineLimit(1)
            }
            .buttonStyle(AppleTactileButtonStyle())

            HStack(spacing: 0) {
                ForEach(Array(swatches.enumerated()), id: \.offset) { _, color in
                    ColorSwatchDot(color: color, isSelected: markup.textColor == color) { markup.textColor = color }
                }
            }

            Button { markup.textHasBackground.toggle() } label: {
                Image(systemName: markup.textHasBackground ? "text.bubble.fill" : "text.bubble")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(markup.textHasBackground ? Color.primary : Color.secondary)
                    .frame(width: 34, height: 34)
                    .background(markup.textHasBackground ? Color.primary.opacity(0.14) : Color.primary.opacity(0.06), in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(AppleTactileButtonStyle())
            .accessibilityLabel("文字底色气泡")
        }
    }
}

struct DrawSubBar: View {
    @Binding var markup: EditorMarkupState
    @State private var showClearConfirm = false
    private let swatches: [Color] = [.red, .orange, .yellow, .green, .blue]

    var body: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(DrawBrushStyle.allCases, id: \.self) { style in
                    Button { markup.brushStyle = style } label: { Label(style.title, systemImage: style.systemImage) }
                }
            } label: {
                Image(systemName: markup.brushStyle.systemImage)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .frame(width: 34, height: 34)
                    .background(Color.primary.opacity(0.10), in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Circle())
            }
            .accessibilityLabel("画笔样式")

            HStack(spacing: 0) {
                ForEach(Array(swatches.enumerated()), id: \.offset) { _, color in
                    ColorSwatchDot(color: color, isSelected: markup.brushColor == color) { markup.brushColor = color }
                }
            }

            BrushWidthChips(brushWidth: $markup.brushWidth)

            Button { showClearConfirm = true } label: {
                Image(systemName: "trash")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(markup.strokes.isEmpty ? Color.secondary.opacity(0.45) : Color.primary)
                    .frame(width: 34, height: 34)
                    .background(Color.primary.opacity(0.08), in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(AppleTactileButtonStyle())
            .disabled(markup.strokes.isEmpty)
            .accessibilityLabel("清空画笔")
            .confirmationDialog("清空所有笔画？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清空笔画", role: .destructive) { markup.strokes.removeAll() }
                Button("取消", role: .cancel) {}
            }
        }
    }
}

struct BeautifySubBar: View {
    @Binding var markup: EditorMarkupState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            DockFilterChip(title: "圆角", isSelected: markup.beautifyCornerRadius > 0) {
                animateChange { markup.beautifyCornerRadius = markup.beautifyCornerRadius > 0 ? 0 : 20 }
            }
            DockFilterChip(title: "阴影", isSelected: markup.beautifyShadow) {
                animateChange { markup.beautifyShadow.toggle() }
            }
            DockFilterChip(title: "外框", isSelected: markup.beautifyFrame) {
                animateChange { markup.beautifyFrame.toggle() }
            }
            if markup.beautifyShadow {
                backgroundPicker
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
    }

    private var backgroundPicker: some View {
        HStack(spacing: 2) {
            ForEach(EditorMarkupState.BeautifyBackground.allCases) { bg in
                let isSelected = markup.beautifyBackground == bg
                Button {
                    animateChange { markup.beautifyBackground = bg }
                } label: {
                    Text(bg.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(isSelected ? Color.primary.opacity(0.14) : Color.clear, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(AppleTactileButtonStyle())
            }
        }
        .padding(.horizontal, 3)
        .background(Color.primary.opacity(0.06), in: Capsule())
        .accessibilityLabel("阴影背景模式")
    }

    private func animateChange(_ updates: () -> Void) {
        withAnimation(AppleMotion.animation(AppleMotion.snappy, reduceMotion: reduceMotion), updates)
    }
}

// MARK: - Reusable Dock Controls

private struct DockFilterChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(isSelected ? Color.primary.opacity(0.14) : Color.primary.opacity(0.06), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Capsule())
                .lineLimit(1)
        }
        .buttonStyle(AppleTactileButtonStyle())
    }
}

private struct ColorSwatchDot: View {
    let color: Color
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle().fill(color).frame(width: 20, height: 20)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                .overlay(Circle().strokeBorder(isSelected ? Color.primary.opacity(0.85) : .clear, lineWidth: 2).padding(-3))
                .frame(width: 30, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(AppleTactileButtonStyle())
    }
}

private struct BrushWidthChips: View {
    @Binding var brushWidth: CGFloat

    private struct Tier: Identifiable { let id, title: String; let value: CGFloat }
    private let tiers: [Tier] = [
        Tier(id: "thin", title: "细", value: 3),
        Tier(id: "medium", title: "中", value: 6),
        Tier(id: "thick", title: "粗", value: 10),
    ]

    private var activeTier: Tier {
        if brushWidth <= 4 { return tiers[0] }
        if brushWidth <= 8 { return tiers[1] }
        return tiers[2]
    }

    var body: some View {
        HStack(spacing: 1) {
            ForEach(tiers) { tier in
                let isSelected = activeTier.id == tier.id
                Button { brushWidth = tier.value } label: {
                    Text(tier.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(isSelected ? Color.primary.opacity(0.14) : Color.clear, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(AppleTactileButtonStyle())
            }
        }
        .padding(.horizontal, 3)
        .background(Color.primary.opacity(0.08), in: Capsule())
        .fixedSize()
        .accessibilityLabel("画笔粗细")
    }
}
