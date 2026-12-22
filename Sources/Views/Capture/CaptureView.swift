// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

/// Single-focus recording studio: one large shutter, a live status headline, a 3-step guide,
/// and a "last recording" card. Finished recordings are prepared in place and pushed straight
/// into the editor.
struct CaptureView: View {
    var server: FrameBridgeServer
    @Environment(AppSettings.self) private var settings
    @Environment(AudioKeepAlive.self) private var keepAlive
    @Environment(\.scenePhase) private var scenePhase

    @State private var loader = CaptureSessionLoader()
    @State private var showEditor = false
    @State private var showSettings = false
    @State private var showPolicySheet = false
    @State private var showDiagnostics = false
    @State private var showDiscardConfirm = false
    @State private var previewItem: CapturePreviewItem?
    @State private var lastAutoOpenedToken = 0
    @Namespace private var captureZoomNamespace

    private var extensionBundleID: String {
        "\(Bundle.main.bundleIdentifier ?? "com.postshot.app").broadcast"
    }

    private var state: CaptureStudioState {
        CaptureStudioState.make(
            phase: server.capturePhase, frameCount: server.frameCount, isProcessing: loader.isProcessing
        )
    }

    var body: some View {
        NavigationStack {
            studioContent
                .background(Color(.systemGroupedBackground).ignoresSafeArea())
                .navigationTitle("录制")
                .toolbar { settingsToolbarItem }
                .navigationDestination(isPresented: $showEditor) { editorDestination }
                .navigationDestination(isPresented: $showDiagnostics) {
                    RecordingDiagnosticsView()
                        .environment(server)
                        .environment(keepAlive)
                }
                .sheet(isPresented: $showSettings) {
                    SettingsView()
                        .environment(settings)
                        .environment(server)
                        .environment(keepAlive)
                }
                .sheet(isPresented: $showPolicySheet) { CapturePolicySheet(server: server) }
                .sheet(item: $previewItem) { item in
                    let sheet = CaptureFramePreviewSheet(
                        initialIndex: item.index, previews: server.previews, frameStore: server.frameStore
                    )
                    if let previewID = server.previews.indices.contains(item.index) ? server.previews[item.index].id : nil {
                        sheet.navigationTransition(.zoom(sourceID: previewID, in: captureZoomNamespace))
                    } else {
                        sheet
                    }
                }
                .confirmationDialog("丢弃这次录制？", isPresented: $showDiscardConfirm, titleVisibility: .visible) {
                    Button("丢弃 \(server.frameCount) 帧", role: .destructive, action: discardRecording)
                    Button("取消", role: .cancel) {}
                }
                .alert("无法整理录制内容", isPresented: loaderErrorBinding) {
                    Button("好", role: .cancel) {}
                } message: {
                    Text(loader.errorMessage ?? "")
                }
        }
        .onChange(of: server.recordingSessionToken) { maybeAutoOpenEditor() }
        .onChange(of: scenePhase) { maybeAutoOpenEditor() }
        .onChange(of: state.isBroadcastActive) { _, active in if active { loader.discard() } }
        .onChange(of: showEditor) { _, open in
            if !open, server.frameCount == 0 { loader.discard() }
        }
        .sensoryFeedback(trigger: server.capturePhase) { _, newPhase in
            guard settings.hapticsEnabled else { return nil }
            switch newPhase {
            case .starting: return .impact(weight: .light)
            case .recording: return .impact(weight: .medium)
            case .finished: return .success
            case .error: return .error
            default: return nil
            }
        }
        .onAppear(perform: maybeAutoOpenEditor)
    }

    // MARK: - Layout

    private var studioContent: some View {
        let current = state
        return ScrollView {
            VStack(spacing: 28) {
                header(current)
                shutterSection(current)
                lowerSection(current)
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 32)
            .appleAnimation(AppleMotion.smooth, value: current)
        }
    }

    private var settingsToolbarItem: some ToolbarContent {
        ToolbarItem(placement: .navigationBarTrailing) {
            Button { showSettings = true } label: {
                Image(systemName: "gearshape").foregroundStyle(.primary)
            }
            .accessibilityLabel("设置")
        }
    }

    private func header(_ current: CaptureStudioState) -> some View {
        VStack(spacing: 6) {
            Text(current.headline)
                .font(.title2.weight(.bold))
                .foregroundStyle(current.tint == .neutral ? Color.primary : current.tint.color)
                .monospacedDigit()
                .contentTransition(.numericText())
            detailLine(current)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func detailLine(_ current: CaptureStudioState) -> some View {
        if server.capturePhase == .recording, !loader.isProcessing, let start = server.recordingStartedAt {
            TimelineView(.periodic(from: start, by: 1)) { context in
                let elapsed = CaptureStudioState.formatElapsed(context.date.timeIntervalSince(start))
                Text("\(elapsed) · \(current.detail)")
            }
        } else {
            Text(current.detail)
        }
    }

    private func shutterSection(_ current: CaptureStudioState) -> some View {
        VStack(spacing: 14) {
            CaptureShutterButton(
                style: current.shutter,
                tint: current.tint.color,
                breathing: current.showsBreathingRing,
                extensionBundleID: extensionBundleID,
                isEnabled: !loader.isProcessing,
                onShutterPressed: {
                    keepAlive.armForBroadcastLaunch()
                    server.markBroadcastStarting()
                }
            )
            CapturePolicyChip(
                summary: CaptureStudioState.policySummary(
                    waitForAppSwitch: server.waitForAppSwitch, extraDelaySeconds: server.extraDelaySeconds
                ),
                isEnabled: !current.isBroadcastActive && server.capturePhase != .starting && !loader.isProcessing
            ) { showPolicySheet = true }
        }
    }

    @ViewBuilder
    private func lowerSection(_ current: CaptureStudioState) -> some View {
        VStack(spacing: 16) {
            if case .error(let msg) = server.capturePhase { errorBanner(message: msg) }
            if server.capturePhase == .finished, !loader.isProcessing {
                CaptureLastRecordingCard(
                    previews: server.previews,
                    zoomNamespace: captureZoomNamespace,
                    onPreview: { previewItem = CapturePreviewItem(index: $0) },
                    onContinue: openEditor,
                    onDiscard: requestDiscard
                )
                .matchedTransitionSource(id: "last-recording", in: captureZoomNamespace)
            } else {
                if current.isBroadcastActive, server.frameCount > 0 { liveStrip }
                CaptureStepGuide(statuses: current.steps)
            }
        }
    }

    private var liveStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("实时画面")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            CaptureFrameStrip(
                previews: server.previews,
                thumbHeight: 96,
                liveWindow: 12,
                zoomNamespace: captureZoomNamespace
            ) {
                previewItem = CapturePreviewItem(index: $0)
            }
        }
        .transition(.opacity)
    }

    private func errorBanner(message: String) -> some View {
        let canContinue = server.frameCount >= CaptureStudioState.minimumStitchFrames
        return VStack(alignment: .leading, spacing: 12) {
            Label {
                Text(message)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .symbolEffect(.bounce, value: message)
            }
            .font(.subheadline)
            .foregroundStyle(.primary)
            .symbolRenderingMode(.multicolor)
            if canContinue {
                Button("仍继续编辑（\(server.frameCount) 帧）") { openEditor() }
                    .buttonStyle(ApplePrimaryButtonStyle())
                HStack(spacing: 10) {
                    Button("查看诊断") { showDiagnostics = true }
                        .buttonStyle(AppleSecondaryButtonStyle())
                    Button("重置", action: discardRecording)
                        .buttonStyle(AppleSecondaryButtonStyle())
                }
            } else {
                HStack(spacing: 10) {
                    Button("查看诊断") { showDiagnostics = true }
                        .buttonStyle(AppleSecondaryButtonStyle())
                    Button("重置", action: discardRecording)
                        .buttonStyle(ApplePrimaryButtonStyle())
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appleCard()
    }

    @ViewBuilder
    private var editorDestination: some View {
        if let model = loader.preparedModel {
            StitchEditorView(
                model: model,
                allowReselectPicker: false,
                onClose: { showEditor = false },
                onExportSucceeded: { server.reset() }
            )
            .environment(settings)
            .navigationTransition(.zoom(sourceID: "last-recording", in: captureZoomNamespace))
        }
    }

    // MARK: - Actions

    private var loaderErrorBinding: Binding<Bool> {
        Binding(
            get: { loader.errorMessage != nil },
            set: { if !$0 { loader.errorMessage = nil } }
        )
    }

    private func openEditor() {
        guard server.frameCount >= CaptureStudioState.minimumStitchFrames else { return }
        loader.prepare(store: server.frameStore, token: server.recordingSessionToken) {
            showEditor = true
        }
    }

    private func requestDiscard() {
        if server.frameCount >= CaptureStudioState.minimumStitchFrames {
            showDiscardConfirm = true
        } else {
            discardRecording()
        }
    }

    private func discardRecording() {
        loader.discard()
        server.reset()
    }

    private func maybeAutoOpenEditor() {
        guard server.capturePhase == .finished,
              server.frameCount >= CaptureStudioState.minimumStitchFrames,
              server.recordingSessionToken != lastAutoOpenedToken,
              scenePhase == .active,
              !showEditor else { return }
        lastAutoOpenedToken = server.recordingSessionToken
        openEditor()
    }
}

extension CaptureTint {
    var color: Color {
        switch self {
        case .neutral: return DesignTokens.ink
        case .recording, .failure: return .red
        case .attention: return .orange
        case .success: return DesignTokens.success
        }
    }
}
