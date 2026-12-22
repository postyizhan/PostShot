// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Small capsule under the shutter summarizing when capture starts; opens `CapturePolicySheet`.
struct CapturePolicyChip: View {
    let summary: String
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "timer")
                Text(summary)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(DesignTokens.inkSubtle, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(AppleTactileButtonStyle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityLabel("开录方式：\(summary)")
    }
}

/// Lightweight sheet for the recording start trigger and countdown delay.
struct CapturePolicySheet: View {
    @Bindable var server: FrameBridgeServer
    @Environment(\.dismiss) private var dismiss

    static let delayOptions = [0, 1, 2, 3, 5]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("切出 PostShot 后再开录", isOn: $server.waitForAppSwitch)
                        .tint(DesignTokens.toggleTint)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("开录延迟")
                        Picker("开录延迟", selection: $server.extraDelaySeconds) {
                            ForEach(Self.delayOptions, id: \.self) { sec in
                                Text(sec == 0 ? "无" : "\(sec) 秒").tag(sec)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    .padding(.vertical, 4)
                } footer: {
                    Text("开启后，发起录屏并切到目标 App 才开始计时采帧；回到本软件时自动暂停，避免录进本软件的界面。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("开录方式")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(.body.weight(.semibold))
                }
            }
        }
        .presentationDetents([.height(320), .medium])
        .presentationDragIndicator(.visible)
        .tint(DesignTokens.ink)
    }
}
