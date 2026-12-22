// SPDX-License-Identifier: AGPL-3.0-or-later
import Photos
import SwiftUI
import UIKit

/// Pure-typography Apple-native settings sheet accessible from every tab.
struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(FrameBridgeServer.self) private var bridgeServer
    @Environment(AudioKeepAlive.self) private var keepAlive
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var photoStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var showOnboarding = false
    @State private var showAlbumPicker = false
    @State private var showBackgroundKeepAliveAlert = false
    @State private var tutorialMode: TutorialMode?

    private static let delayOptions = [0, 1, 2, 3, 5]

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            List {
                exportAndCleanupSection
                recordingAndFeedbackSection
                guidanceSection
                permissionsAndAboutSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(.body.weight(.semibold))
                }
            }
            .fullScreenCover(isPresented: $showOnboarding) {
                OnboardingView()
                    .environment(settings)
            }
            .sheet(item: $tutorialMode) { mode in
                GuideTutorialSheet(mode: mode)
            }
            .sheet(isPresented: $showAlbumPicker) {
                AlbumPickerSheet(selectedAlbumName: $settings.targetAlbumName)
            }
            .alert("需保持 PostShot 在后台运行", isPresented: $showBackgroundKeepAliveAlert) {
                Button("取消", role: .cancel) {}
                Button("开启") { settings.backgroundKeepAliveEnabled = true }
            } message: {
                Text("开启后，在其他 App 中可直接从控制中心发起录屏。请勿上滑关闭 PostShot 后台，否则无法接收画面；后台待命会略微增加耗电。")
            }
            .onAppear(perform: refreshPhotoStatus)
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                refreshPhotoStatus()
            }
        }
        .tint(DesignTokens.ink)
    }

    // MARK: - 1. Export & Cleanup

    private var exportAndCleanupSection: some View {
        @Bindable var settings = settings
        return Section {
            Picker("默认格式", selection: $settings.defaultExportFormat) {
                ForEach(ExportFormat.allCases) { format in
                    Text(format.displayName).tag(format)
                }
            }
            .tint(.secondary)

            if settings.defaultExportFormat.supportsQuality {
                exportQualityRow
            }

            Button { showAlbumPicker = true } label: {
                HStack {
                    Text("默认保存相册")
                    Spacer()
                    Text(settings.targetAlbumDisplayName)
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .foregroundStyle(.primary)
            .buttonStyle(AppleTactileButtonStyle())

            Toggle("自动去除右侧滚动条", isOn: $settings.removeScrollIndicatorByDefault)
                .tint(DesignTokens.toggleTint)

            Picker("原图清理策略", selection: $settings.originalCleanupPolicy) {
                ForEach(OriginalCleanupPolicy.allCases) { policy in
                    Text(policy.displayName).tag(policy)
                }
            }
            .tint(.secondary)

            Toggle("分享后同时保存到相册", isOn: $settings.saveStitchedOnShare)
                .tint(DesignTokens.toggleTint)
        } header: {
            Text("导出与清理")
        } footer: {
            Text(settings.originalCleanupPolicy.subtitle)
        }
    }

    private var exportQualityRow: some View {
        @Bindable var settings = settings
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("图片质量")
                Spacer()
                Text("\(Int((settings.exportQuality * 100).rounded()))%")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: $settings.exportQuality, in: 0.1...1.0, step: 0.05)
                .tint(DesignTokens.ink)
        }
        .padding(.vertical, 2)
    }

    // MARK: - 2. Recording & Feedback

    private var backgroundKeepAliveBinding: Binding<Bool> {
        Binding(
            get: { settings.backgroundKeepAliveEnabled },
            set: { newValue in
                if newValue && !settings.backgroundKeepAliveEnabled {
                    showBackgroundKeepAliveAlert = true
                } else {
                    settings.backgroundKeepAliveEnabled = false
                }
            }
        )
    }

    private var recordingAndFeedbackSection: some View {
        @Bindable var settings = settings
        @Bindable var bridgeServer = bridgeServer
        return Section("滚动录屏与反馈") {
            Toggle("切出 PostShot 后再开录", isOn: $bridgeServer.waitForAppSwitch)
                .tint(DesignTokens.toggleTint)
                .disabled(bridgeServer.isBroadcastActive)

            Picker("开录延迟", selection: $bridgeServer.extraDelaySeconds) {
                ForEach(Self.delayOptions, id: \.self) { sec in
                    Text(sec == 0 ? "无延迟" : "\(sec) 秒").tag(sec)
                }
            }
            .tint(.secondary)
            .disabled(bridgeServer.isBroadcastActive)

            Toggle("控制中心快捷起录", isOn: backgroundKeepAliveBinding)
                .tint(DesignTokens.toggleTint)

            Toggle("开录提示音", isOn: $settings.soundEnabled)
                .tint(DesignTokens.toggleTint)

            Toggle("触觉反馈", isOn: $settings.hapticsEnabled)
                .tint(DesignTokens.toggleTint)
        }
    }

    // MARK: - 3. Guidance

    private var guidanceSection: some View {
        Section("使用指南") {
            ForEach(TutorialMode.allCases) { mode in
                Button { tutorialMode = mode } label: {
                    HStack {
                        Text("\(mode.title)教程")
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .foregroundStyle(.primary)
                .buttonStyle(AppleTactileButtonStyle())
            }

            Button("重新查看欢迎介绍") { showOnboarding = true }
                .foregroundStyle(.primary)
                .buttonStyle(AppleTactileButtonStyle())
        }
    }

    // MARK: - 4. Permissions & About

    private var permissionsAndAboutSection: some View {
        Section("权限与关于") {
            LabeledContent("相册权限") {
                Text(photoStatusText)
                    .foregroundStyle(photoStatusColor)
            }

            Button {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                openURL(url)
            } label: {
                HStack {
                    Text("前往系统设置")
                    Spacer()
                    Image(systemName: "arrow.up.forward.app")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .foregroundStyle(.primary)
            .buttonStyle(AppleTactileButtonStyle())

            NavigationLink("录制连接诊断") {
                RecordingDiagnosticsView()
                    .environment(bridgeServer)
                    .environment(keepAlive)
            }

            LabeledContent("版本") {
                Text(appVersion)
                    .foregroundStyle(.secondary)
            }

            NavigationLink("开源许可证") {
                LicenseDetailView()
            }
        }
    }

    // MARK: - Helpers

    private func refreshPhotoStatus() {
        photoStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    private var photoStatusText: String {
        switch photoStatus {
        case .authorized:           return "已授权"
        case .limited:              return "部分授权"
        case .denied, .restricted:  return "已拒绝"
        default:                    return "未授权"
        }
    }

    private var photoStatusColor: Color {
        switch photoStatus {
        case .authorized:           return DesignTokens.success
        case .limited:              return .primary
        case .denied, .restricted:  return .red
        default:                    return .secondary
        }
    }

    private var appVersion: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return "\(v) (\(b))"
    }
}

// MARK: - Helper Subviews

struct RecordingDiagnosticsView: View {
    @Environment(FrameBridgeServer.self) private var bridgeServer
    @Environment(AudioKeepAlive.self) private var keepAlive

    var body: some View {
        List {
            Section("本地回环桥接状态") {
                LabeledContent("当前阶段", value: bridgeServer.status)
                LabeledContent("监听状态", value: bridgeServer.diagnosticStatus)
                LabeledContent("后台保活", value: keepAlive.status.displayText)
                LabeledContent("已采集帧数", value: "\(bridgeServer.frameCount)")
                LabeledContent("最后控制消息", value: bridgeServer.lastControl)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("录制连接诊断")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LicenseDetailView: View {
    var body: some View {
        ScrollView {
            Text("""
            PostShot
            Copyright © 2026 PostShot contributors

            This program is free software: you can redistribute it and/or modify \
            it under the terms of the GNU Affero General Public License as published by \
            the Free Software Foundation, either version 3 of the License, or \
            (at your option) any later version.

            This program is distributed in the hope that it will be useful, \
            but WITHOUT ANY WARRANTY; without even the implied warranty of \
            MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the \
            GNU Affero General Public License for more details.

            Source code: https://github.com/postyizhan/PostShot
            License: GNU AGPL-3.0-or-later
            """)
            .font(.caption.monospaced())
            .padding()
        }
        .navigationTitle("开源许可证")
        .navigationBarTitleDisplayMode(.inline)
    }
}
