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
        HStack(spacing: 6) { content() }
            .padding(.horizontal, 6)
    }
}

/// Hairline vertical divider separating groups inside a 44pt Liquid Glass sub-bar.
struct DockBarDivider: View {
    var body: some View { Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 18) }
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
                .accessibilityAddTraits(isSelected ? .isSelected : [])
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

struct TextSubBar: View {
    @Binding var markup: EditorMarkupState
    let onAddTextSticker: () -> Void
    private let swatches: [(color: Color, label: String)] = [
        (.white, "白色"), (.black, "黑色"), (.blue, "蓝色"), (.red, "红色"), (.yellow, "黄色"),
    ]

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onAddTextSticker) {
                Text("+ 文字")
                    .font(.caption.weight(.semibold)).foregroundStyle(.primary)
                    .padding(.horizontal, 12).frame(minHeight: 32)
                    .background(Color.primary.opacity(0.10), in: Capsule())
                    .frame(minHeight: 44).contentShape(Capsule()).lineLimit(1)
            }
            .buttonStyle(AppleTactileButtonStyle())

            DockBarDivider()

            HStack(spacing: 0) {
                ForEach(Array(swatches.enumerated()), id: \.offset) { _, swatch in
                    ColorSwatchDot(color: swatch.color, label: swatch.label, isSelected: markup.textColor == swatch.color) {
                        markup.textColor = swatch.color
                    }
                }
            }

            DockBarDivider()

            Button { markup.textHasBackground.toggle() } label: {
                Image(systemName: markup.textHasBackground ? "text.bubble.fill" : "text.bubble")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(markup.textHasBackground ? Color.primary : Color.secondary)
                    .frame(width: 32, height: 32)
                    .background(markup.textHasBackground ? Color.primary.opacity(0.12) : Color.clear, in: Circle())
                    .frame(minWidth: 44, minHeight: 44).contentShape(Circle())
            }
            .buttonStyle(AppleTactileButtonStyle())
            .accessibilityLabel("文字底色气泡")
            .accessibilityAddTraits(markup.textHasBackground ? .isSelected : [])
        }
    }
}

struct DrawSubBar: View {
    @Binding var markup: EditorMarkupState
    private let swatches: [(color: Color, label: String)] = [
        (.red, "红色"), (.orange, "橙色"), (.yellow, "黄色"), (.green, "绿色"), (.blue, "蓝色"),
    ]

    var body: some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(DrawBrushStyle.allCases, id: \.self) { style in
                    Button { markup.brushStyle = style } label: { Label(style.title, systemImage: style.systemImage) }
                }
            } label: {
                Image(systemName: markup.brushStyle.systemImage)
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .frame(width: 32, height: 32)
                    .background(Color.primary.opacity(0.10), in: Circle())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Circle())
            }
            .accessibilityLabel("画笔样式")

            DockBarDivider()

            HStack(spacing: 0) {
                ForEach(Array(swatches.enumerated()), id: \.offset) { _, swatch in
                    ColorSwatchDot(color: swatch.color, label: swatch.label, isSelected: markup.brushColor == swatch.color) {
                        markup.brushColor = swatch.color
                    }
                }
            }

            DockBarDivider()

            BrushWidthChips(brushWidth: $markup.brushWidth)
        }
    }
}

struct BeautifySubBar: View {
    @Binding var markup: EditorMarkupState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 6) {
            DockFilterChip(title: "圆角", isSelected: markup.beautifyCornerRadius > 0) {
                animateChange {
                    let radius = EditorBeautifyPreferences.appleCornerRadius
                    markup.beautifyCornerRadius = markup.beautifyCornerRadius > 0 ? 0 : radius
                }
            }
            DockFilterChip(title: "阴影", isSelected: markup.beautifyShadow) {
                animateChange { markup.beautifyShadow.toggle() }
            }
            DockFilterChip(title: "外框", isSelected: markup.beautifyFrame) {
                animateChange { markup.beautifyFrame.toggle() }
            }
            if markup.beautifyShadow {
                DockBarDivider()
                    .transition(.opacity)
                shadowStyleMenu
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }
        }
    }

    private var shadowStyleMenu: some View {
        Menu {
            ForEach(EditorMarkupState.BeautifyBackground.allCases) { bg in
                Button {
                    animateChange { markup.beautifyBackground = bg }
                } label: {
                    if markup.beautifyBackground == bg {
                        Label(bg.title, systemImage: "checkmark")
                    } else {
                        Text(bg.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(markup.beautifyBackground.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Color.primary.opacity(0.08), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .accessibilityLabel("阴影风格")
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
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .padding(.horizontal, 12).frame(minHeight: 32)
                .background(isSelected ? Color.primary.opacity(0.12) : Color.clear, in: Capsule())
                .frame(minHeight: 44).contentShape(Capsule()).lineLimit(1)
        }
        .buttonStyle(AppleTactileButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct ColorSwatchDot: View {
    let color: Color
    let label: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle().fill(color).frame(width: 20, height: 20)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                .overlay(Circle().strokeBorder(isSelected ? Color.primary.opacity(0.85) : .clear, lineWidth: 2).padding(-3))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(AppleTactileButtonStyle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct BrushWidthChips: View {
    @Binding var brushWidth: CGFloat
    @Namespace private var widthNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        HStack(spacing: 0) {
            ForEach(tiers) { tier in
                let isSelected = activeTier.id == tier.id
                Button {
                    withAnimation(AppleMotion.animation(AppleMotion.snappy, reduceMotion: reduceMotion)) {
                        brushWidth = tier.value
                    }
                } label: {
                    Text(tier.title)
                        .font(.caption.weight(isSelected ? .semibold : .medium))
                        .lineLimit(1)
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 32)
                        .background {
                            if isSelected {
                                Capsule().fill(Color.primary.opacity(0.12))
                                    .matchedGeometryEffect(id: "brushWidthActive", in: widthNamespace)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(AppleTactileButtonStyle())
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .fixedSize()
        .accessibilityLabel("画笔粗细")
    }
}
