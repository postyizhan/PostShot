// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Contextual Liquid Glass sub-bar for manual and Vision auto-redaction controls.
struct RedactSubBar: View {
    @Binding var markup: EditorMarkupState
    var isScanningRedact: Bool = false
    var onRescanAutoRedact: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 4) {
            RedactModeToggle(selection: $markup.redactMode)
            DockBarDivider()
            if markup.redactMode == .manual {
                manualControls
            } else {
                autoControls
            }
        }
    }

    @ViewBuilder
    private var manualControls: some View {
        RedactStyleChips(selection: $markup.manualRedactStyle)
        DockBarDivider()
        let hasRedactStrokes = markup.strokes.contains { $0.redactStyle != nil }
        Button {
            markup.strokes.removeAll { $0.redactStyle != nil }
        } label: {
            Image(systemName: "trash")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(hasRedactStrokes ? Color.primary : Color.secondary.opacity(0.45))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Circle())
        }
        .buttonStyle(AppleTactileButtonStyle())
        .disabled(!hasRedactStrokes)
        .accessibilityLabel("清空手动打码")
    }

    @ViewBuilder
    private var autoControls: some View {
        autoStatusLabel
        DockBarDivider()
        categoryFilterButton
        autoStyleMenu
        if let onRescanAutoRedact { rescanButton(action: onRescanAutoRedact) }
    }

    private var categoryFilterButton: some View {
        Menu { categoryFilterMenu } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .frame(minWidth: 44, minHeight: 44).contentShape(Circle())
        }
        .accessibilityLabel("敏感类型筛选")
    }

    private var autoStyleMenu: some View {
        Menu {
            ForEach(ManualRedactStyle.allCases) { style in
                Button { markup.autoRedactStyle = style } label: {
                    if markup.autoRedactStyle == style { Label(style.title, systemImage: "checkmark") }
                    else { Text(style.title) }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(markup.autoRedactStyle.title)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.primary)
            .padding(.horizontal, 10).frame(height: 32)
            .background(Color.primary.opacity(0.08), in: Capsule())
            .frame(minHeight: 44).contentShape(Capsule())
        }
        .accessibilityLabel("自动打码样式")
    }

    private func rescanButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "arrow.clockwise")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isScanningRedact ? Color.secondary.opacity(0.5) : Color.primary)
                .frame(minWidth: 44, minHeight: 44).contentShape(Circle())
        }
        .buttonStyle(AppleTactileButtonStyle()).disabled(isScanningRedact)
        .accessibilityLabel("重新扫描敏感信息")
    }

    @ViewBuilder
    private var autoStatusLabel: some View {
        if isScanningRedact {
            HStack(spacing: 5) { ProgressView().controlSize(.small); Text("识别中…") }
                .font(.caption.weight(.medium)).foregroundStyle(.secondary).padding(.horizontal, 4).lineLimit(1)
        } else {
            let enabledCount = markup.autoRedactRegions.filter(\.isEnabled).count
            Text(markup.autoRedactRegions.isEmpty ? "无敏感项" : "命中 \(enabledCount)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(enabledCount > 0 ? Color.primary : Color.secondary)
                .padding(.horizontal, 4).lineLimit(1)
        }
    }

    @ViewBuilder
    private var categoryFilterMenu: some View {
        ForEach(AutoRedactCategory.allCases) { category in
            Button { toggleAutoCategory(category) } label: {
                if markup.autoRedactTargets.contains(category) { Label(category.title, systemImage: "checkmark") }
                else { Text(category.title) }
            }
        }
    }

    private func toggleAutoCategory(_ category: AutoRedactCategory) {
        let shouldEnable = !markup.autoRedactTargets.contains(category)
        if shouldEnable { markup.autoRedactTargets.insert(category) }
        else { markup.autoRedactTargets.remove(category) }
        for idx in markup.autoRedactRegions.indices where markup.autoRedactRegions[idx].category == category {
            markup.autoRedactRegions[idx].isEnabled = shouldEnable
        }
    }
}

private struct RedactModeToggle: View {
    @Binding var selection: RedactMode
    @Namespace private var modeNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            RedactSegmentButton(title: "手动", isSelected: selection == .manual, padH: 10,
                                id: "redactModeActive", namespace: modeNamespace, reduceMotion: reduceMotion) { selection = .manual }
            RedactSegmentButton(title: "自动", isSelected: selection == .auto, padH: 10,
                                id: "redactModeActive", namespace: modeNamespace, reduceMotion: reduceMotion) { selection = .auto }
        }
        .fixedSize()
    }
}

private struct RedactStyleChips: View {
    @Binding var selection: ManualRedactStyle
    @Namespace private var styleNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ManualRedactStyle.allCases) { style in
                RedactSegmentButton(title: style.title, isSelected: selection == style, padH: 9,
                                    id: "redactStyleActive", namespace: styleNamespace, reduceMotion: reduceMotion) { selection = style }
            }
        }
        .fixedSize()
    }
}

private struct RedactSegmentButton: View {
    let title: String
    let isSelected: Bool
    let padH: CGFloat
    let id: String
    let namespace: Namespace.ID
    let reduceMotion: Bool
    let action: () -> Void

    var body: some View {
        Button {
            withAnimation(AppleMotion.animation(AppleMotion.snappy, reduceMotion: reduceMotion), action)
        } label: {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .medium)).lineLimit(1)
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .padding(.horizontal, padH).frame(height: 32)
                .background {
                    if isSelected {
                        Capsule().fill(Color.primary.opacity(0.12)).matchedGeometryEffect(id: id, in: namespace)
                    }
                }
                .frame(minHeight: 44).contentShape(Capsule())
        }
        .buttonStyle(AppleTactileButtonStyle())
    }
}
