// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Compact in-place sheet for adjusting screen-recording start trigger and countdown delay.
struct CapturePolicySheet: View {
    @ObservedObject var server: FrameBridgeServer
    @Environment(\.dismiss) private var dismiss

    private static let delayOptions = [0, 1, 2, 3, 5]

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("切出本软件后自动开录", isOn: $server.waitForAppSwitch)
                        .tint(DesignTokens.toggleTint)

                    Picker("开录缓冲延迟", selection: $server.extraDelaySeconds) {
                        ForEach(Self.delayOptions, id: \.self) { sec in
                            Text(sec == 0 ? "无延迟" : "\(sec) 秒").tag(sec)
                        }
                    }
                    .tint(.secondary)
                } footer: {
                    Text("开启“切出本软件后自动开录”后，发起录屏并切换到目标 App 才开始倒计时采帧；返回本软件时自动暂停，防止录进应用界面。")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("录屏行为")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(.body.weight(.semibold))
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        .tint(DesignTokens.ink)
    }
}
