// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Contextual Liquid Glass sub-bar for manual and Vision auto-redaction controls.
struct RedactSubBar: View {
    @Binding var markup: EditorMarkupState
    var isScanningRedact: Bool = false
    var onRescanAutoRedact: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 6) {
            RedactModeToggle(selection: $markup.redactMode)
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
        let hasRedactStrokes = markup.strokes.contains { $0.redactStyle != nil }
        Button {
            markup.strokes.removeAll { $0.redactStyle != nil }
        } label: {
            Image(systemName: "trash")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(hasRedactStrokes ? Color.primary : Color.secondary.opacity(0.45))
                .frame(width: 34, height: 34)
                .background(Color.primary.opacity(0.08), in: Circle())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Circle())
        }
        .buttonStyle(AppleTactileButtonStyle())
        .disabled(!hasRedactStrokes)
        .accessibilityLabel("清空手动打码")
    }

    @ViewBuilder
    private var autoControls: some View {
        autoStatusBadge
        categoryFilterButton
        autoStyleMenu
        if let onRescanAutoRedact {
            rescanButton(action: onRescanAutoRedact)
        }
    }

    private var categoryFilterButton: some View {
        Menu { categoryFilterMenu } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .background(Color.primary.opacity(0.08), in: Circle())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Circle())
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
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.08), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .accessibilityLabel("自动打码样式")
    }

    private func rescanButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "arrow.clockwise")
                Text("重扫")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(isScanningRedact ? Color.secondary.opacity(0.5) : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.08), in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(AppleTactileButtonStyle())
        .disabled(isScanningRedact)
        .accessibilityLabel("重新扫描敏感信息")
    }

    @ViewBuilder
    private var autoStatusBadge: some View {
        if isScanningRedact {
            HStack(spacing: 5) {
                ProgressView().controlSize(.small)
                Text("识别中…")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.08), in: Capsule())
            .lineLimit(1)
        } else {
            let enabledCount = markup.autoRedactRegions.filter(\.isEnabled).count
            let label = markup.autoRedactRegions.isEmpty ? "未发现敏感项" : "命中 \(enabledCount) 处"
            Text(label)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(enabledCount > 0 ? Color.primary : Color.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(enabledCount > 0 ? 0.10 : 0.06), in: Capsule())
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var categoryFilterMenu: some View {
        ForEach(AutoRedactCategory.allCases) { category in
            Button { toggleAutoCategory(category) } label: {
                if markup.autoRedactTargets.contains(category) {
                    Label(category.title, systemImage: "checkmark")
                } else {
                    Text(category.title)
                }
            }
        }
    }

    private func toggleAutoCategory(_ category: AutoRedactCategory) {
        let shouldEnable: Bool
        if markup.autoRedactTargets.contains(category) {
            markup.autoRedactTargets.remove(category)
            shouldEnable = false
        } else {
            markup.autoRedactTargets.insert(category)
            shouldEnable = true
        }
        for idx in markup.autoRedactRegions.indices where markup.autoRedactRegions[idx].category == category {
            markup.autoRedactRegions[idx].isEnabled = shouldEnable
        }
    }
}

private struct RedactModeToggle: View {
    @Binding var selection: RedactMode

    var body: some View {
        HStack(spacing: 2) {
            modeButton(.manual, title: "手动")
            modeButton(.auto, title: "自动")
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

private struct RedactStyleChips: View {
    @Binding var selection: ManualRedactStyle

    var body: some View {
        HStack(spacing: 2) {
            ForEach(ManualRedactStyle.allCases) { style in
                let isSelected = selection == style
                Button { selection = style } label: {
                    Text(style.title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .padding(.horizontal, 9)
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
    }
}
