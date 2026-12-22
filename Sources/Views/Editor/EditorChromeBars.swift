// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Neutral Liquid Glass bottom bar for the Preview state (`[编辑]  [拷贝]  [导出]`).
struct PreviewBottomBar: View {
    var canExport: Bool
    var canEdit: Bool
    var isCopying: Bool = false
    var onShare: () -> Void
    var onCopy: () -> Void
    var onEnterEdit: () -> Void

    var body: some View {
        LiquidGlassGroup(spacing: 12) {
            HStack(spacing: 12) {
                neutralCapsuleButton(
                    title: "编辑",
                    systemImage: "slider.horizontal.3",
                    isEnabled: canEdit,
                    action: onEnterEdit
                )

                neutralCapsuleButton(
                    title: isCopying ? "拷贝中" : "拷贝",
                    systemImage: "doc.on.doc",
                    isEnabled: canExport && !isCopying,
                    action: onCopy
                )

                exportPrimaryButton
            }
        }
    }

    private func neutralCapsuleButton(
        title: String,
        systemImage: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.semibold))
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 18)
            .frame(height: 50)
            .liquidGlass(in: Capsule(), interactive: true)
            .contentShape(Capsule())
        }
        .buttonStyle(AppleTactileButtonStyle())
        .disabled(!isEnabled)
    }

    private var exportPrimaryButton: some View {
        Button(action: onShare) {
            HStack(spacing: 6) {
                Image(systemName: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
                Text("导出")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(DesignTokens.onInk)
            .padding(.horizontal, 20)
            .frame(height: 50)
            .background(DesignTokens.ink, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(AppleTactileButtonStyle())
        .disabled(!canExport)
    }
}

/// Single-row top action bar in Unified Edit Mode (`取消`, auto-hiding Undo/Redo capsule, always-enabled `完成`).
struct EditTopBar: View {
    var hasEdits: Bool
    var canUndo: Bool
    var canRedo: Bool
    @Binding var showDiscardConfirm: Bool
    var onCancel: () -> Void
    var onConfirmDiscard: () -> Void
    var onUndo: () -> Void
    var onRedo: () -> Void
    var onDone: () -> Void

    private var showsHistoryCapsule: Bool { canUndo || canRedo }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onCancel) {
                Text("取消")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .padding(.horizontal, 16)
                    .frame(height: 44)
                    .liquidGlass(in: Capsule(), interactive: true)
                    .contentShape(Capsule())
            }
            .buttonStyle(AppleTactileButtonStyle())
            .fixedSize(horizontal: true, vertical: false)
            .confirmationDialog("放弃本次编辑？", isPresented: $showDiscardConfirm, titleVisibility: .visible) {
                Button("放弃修改", role: .destructive, action: onConfirmDiscard)
                Button("继续编辑", role: .cancel) {}
            }

            Spacer(minLength: 6)

            if showsHistoryCapsule {
                undoRedoCapsule
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }

            Spacer(minLength: 6)

            doneButton
        }
        .appleAnimation(AppleMotion.snappy, value: showsHistoryCapsule)
    }

    private var undoRedoCapsule: some View {
        HStack(spacing: 0) {
            historyButton(
                systemImage: "arrow.uturn.backward",
                accessibilityLabel: "撤销",
                isEnabled: canUndo,
                action: onUndo
            )
            DockBarDivider()
            historyButton(
                systemImage: "arrow.uturn.forward",
                accessibilityLabel: "重做",
                isEnabled: canRedo,
                action: onRedo
            )
        }
        .padding(.horizontal, 4)
        .frame(height: 44)
        .liquidGlass(in: Capsule(), interactive: true)
    }

    private func historyButton(
        systemImage: String,
        accessibilityLabel: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(isEnabled ? Color.primary : Color.secondary.opacity(0.4))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(AppleTactileButtonStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabel)
    }

    private var doneButton: some View {
        Button(action: onDone) {
            Text("完成")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(hasEdits ? DesignTokens.onInk : Color.primary)
                .lineLimit(1)
                .padding(.horizontal, 18)
                .frame(height: 44)
                .background {
                    if hasEdits {
                        Capsule().fill(DesignTokens.ink)
                    } else {
                        Capsule().fill(Color.clear).liquidGlass(in: Capsule(), interactive: true)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(AppleTactileButtonStyle())
        .fixedSize(horizontal: true, vertical: false)
        .appleAnimation(AppleMotion.snappy, value: hasEdits)
    }
}

/// Floating Liquid Glass title capsule for Preview mode (`拼接结果` + pixel dimensions).
struct PreviewTitleCapsule: View {
    let subtitle: String

    var body: some View {
        VStack(spacing: 1) {
            Text("拼接结果")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(subtitle)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 7)
        .liquidGlass(in: Capsule())
    }
}

/// Top-right overflow menu in Preview mode (`管理原图`, `去除右侧滚动条`, `恢复自动裁剪`).
struct PreviewMoreMenu: View {
    var model: StitchViewModel
    let onManageFrames: () -> Void

    var body: some View {
        Menu {
            Button(action: onManageFrames) {
                Label("管理原图", systemImage: "photo.stack")
            }
            Button {
                model.removeScrollIndicator.toggle()
                if model.images.count >= 2, !model.isStitching {
                    model.recompositeOutput()
                }
            } label: {
                if model.removeScrollIndicator {
                    Label("去除右侧滚动条", systemImage: "checkmark")
                } else {
                    Text("去除右侧滚动条")
                }
            }
            .disabled(model.isStitching)

            Button { Task { await model.resetOutputCropToAutoDetected() } } label: {
                Label("恢复自动裁剪", systemImage: "crop.rotate")
            }
            .disabled(model.images.count < 2 || model.isStitching)
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .liquidGlass(in: Circle(), interactive: true)
                .contentShape(Circle())
        }
        .accessibilityLabel("更多选项")
    }
}
