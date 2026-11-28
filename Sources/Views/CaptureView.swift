// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

/// Pure screen-recording studio tab: single unambiguous broadcast trigger,
/// live capture summary row, and collected frame grid.
struct CaptureView: View {
    private var extensionBundleID: String {
        "\(Bundle.main.bundleIdentifier ?? "com.postshot.app").broadcast"
    }

    @ObservedObject var server: FrameBridgeServer
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var showReview = false
    @State private var showSettings = false
    @State private var showPolicySheet = false
    @State private var previewIndex: Int?
    @State private var pulseActive = false
    @State private var lastAutoOpenedToken = 0

    private let columns = [GridItem(.adaptive(minimum: 84), spacing: 10)]

    var body: some View {
        NavigationStack {
            studioScrollContent
                .background(Color(.systemGroupedBackground).ignoresSafeArea())
                .navigationTitle("录制")
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button { showSettings = true } label: {
                            Image(systemName: "gearshape")
                                .foregroundStyle(.primary)
                        }
                        .accessibilityLabel("设置")
                    }
                }
                .navigationDestination(isPresented: $showReview) {
                    CaptureReviewView(
                        store: server.frameStore,
                        onCleanupRecordingCache: { server.reset() }
                    ).environmentObject(settings)
                }
                .sheet(isPresented: $showSettings) {
                    SettingsView().environmentObject(settings)
                }
                .sheet(isPresented: $showPolicySheet) {
                    CapturePolicySheet(server: server)
                }
                .sheet(item: previewSheetBinding) { item in
                    CaptureFramePreviewSheet(
                        initialIndex: item.index,
                        previews: server.previews,
                        frameStore: server.frameStore
                    )
                }
        }
        .onChange(of: server.capturePhase) { _ in updatePulseState() }
        .onChange(of: reduceMotion) { _ in updatePulseState() }
        .onChange(of: server.recordingSessionToken) { _ in maybeAutoOpenReview() }
        .onChange(of: scenePhase) { _ in maybeAutoOpenReview() }
        .onAppear {
            updatePulseState()
            maybeAutoOpenReview()
        }
    }

    private var studioScrollContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                recordTriggerCard
                capturePolicyRow
                if server.isFinished { finishedBanner }
                if server.frameCount > 0 {
                    stitchButton
                    frameGrid
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
    }

    private var previewSheetBinding: Binding<PreviewItem?> {
        Binding(
            get: { previewIndex.map { PreviewItem(index: $0) } },
            set: { previewIndex = $0?.index }
        )
    }

    // MARK: - Single Recording Trigger

    private var isCapturing: Bool { server.capturePhase == .recording }

    private var phasePresentation: (title: String, tint: Color) {
        switch server.capturePhase {
        case .ready:
            return ("滚动录屏", .secondary)
        case .waitingForSwitch, .countingDown:
            return ("等待开始", .orange)
        case .recording:
            return ("正在采集 · \(server.frameCount) 帧", .red)
        case .pausedInForeground:
            return ("已暂停 · \(server.frameCount) 帧", .orange)
        case .finished:
            return ("采集完成 · 共 \(server.frameCount) 帧", DesignTokens.success)
        case .error:
            return ("连接异常", .red)
        }
    }

    private var recordTriggerCard: some View {
        let presentation = phasePresentation
        let ringColor: Color = isCapturing ? .red : (presentation.tint == .secondary ? .primary : presentation.tint)

        return VStack(spacing: 14) {
            triggerButtonRing(ringColor: ringColor)
                .padding(.top, 4)

            VStack(spacing: 8) {
                Text(presentation.title)
                    .font(.title3.weight(.semibold))

                Text(server.status)
                    .capsuleLabelStyle(tint: presentation.tint)
                    .multilineTextAlignment(.center)

                Text("开启录制 · 切出页面滚动 · 停录拼接")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .padding(.horizontal, 18)
        .appleCard()
    }

    private func triggerButtonRing(ringColor: Color) -> some View {
        ZStack {
            Circle()
                .fill((isCapturing ? Color.red : Color.primary).opacity(isCapturing ? 0.14 : 0.06))
                .frame(width: 108, height: 108)
                .scaleEffect(pulseActive ? 1.12 : 1.0)
                .animation(
                    pulseActive ? .easeInOut(duration: 1.1).repeatForever(autoreverses: true) : .default,
                    value: pulseActive
                )
                .allowsHitTesting(false)

            Circle()
                .strokeBorder(ringColor.opacity(isCapturing ? 0.45 : 0.18), lineWidth: 1.5)
                .frame(width: 88, height: 88)
                .allowsHitTesting(false)

            BroadcastPickerButton(extensionBundleID: extensionBundleID, isCapturing: isCapturing)
                .frame(width: 88, height: 88)
        }
    }

    // MARK: - Compact Policy Summary Row

    private var capturePolicyRow: some View {
        Button { showPolicySheet = true } label: {
            HStack(spacing: 12) {
                Text("录屏行为")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(capturePolicySummary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .appleCard(cornerRadius: 16)
        }
        .buttonStyle(AppleCardPressButtonStyle())
    }

    private var capturePolicySummary: String {
        let modeText = server.waitForAppSwitch ? "切出自动开录" : "立即开录"
        if server.extraDelaySeconds > 0 {
            return "\(modeText) · +\(server.extraDelaySeconds)s"
        }
        return modeText
    }

    // MARK: - Finished Banner & Frame Grid

    private var finishedBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(DesignTokens.success)
            Text("录制完成，共 \(server.frameCount) 帧")
                .font(.subheadline.weight(.medium))
            Spacer()
            Button("重录") {
                server.reset()
            }
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(DesignTokens.inkSubtle, in: Capsule())
            .foregroundStyle(.primary)
        }
        .padding(14)
        .appleCard(cornerRadius: 16)
    }

    private var stitchButton: some View {
        Button {
            showReview = true
        } label: {
            Label("进入编辑器拼接 (\(server.frameCount) 帧)", systemImage: "arrow.down.to.line.compact")
        }
        .buttonStyle(ApplePrimaryButtonStyle())
        .disabled(server.frameCount < 2)
    }

    private var frameGrid: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(Array(server.previews.enumerated()), id: \.element.id) { index, item in
                Button {
                    previewIndex = index
                } label: {
                    Color(.tertiarySystemGroupedBackground)
                        .frame(height: 144)
                        .overlay {
                            Image(uiImage: item.thumbnail)
                                .resizable()
                                .scaledToFill()
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(alignment: .topLeading) {
                            Text("\(index + 1)")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(.ultraThinMaterial, in: Capsule())
                                .padding(6)
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func updatePulseState() {
        pulseActive = server.capturePhase == .recording && !reduceMotion
    }

    private func maybeAutoOpenReview() {
        guard server.capturePhase == .finished,
              server.frameCount >= 2,
              server.recordingSessionToken != lastAutoOpenedToken,
              scenePhase == .active,
              !showReview else { return }
        lastAutoOpenedToken = server.recordingSessionToken
        showReview = true
    }
}

private struct PreviewItem: Identifiable {
    let index: Int
    var id: Int { index }
}

/// Full-screen dark frame inspector that streams full-resolution frames from `CaptureFrameStore`
/// on demand while showing immediate thumbnail placeholders and keeping memory bounded.
private struct CaptureFramePreviewSheet: View {
    let previews: [FrameBridgeServer.CapturedPreview]
    let frameStore: CaptureFrameStore

    @Environment(\.dismiss) private var dismiss
    @State private var currentIndex: Int
    @State private var loadedImages: [Int: UIImage] = [:]

    init(initialIndex: Int, previews: [FrameBridgeServer.CapturedPreview], frameStore: CaptureFrameStore) {
        self.previews = previews
        self.frameStore = frameStore
        let clamped = previews.isEmpty ? 0 : min(max(0, initialIndex), previews.count - 1)
        self._currentIndex = State(initialValue: clamped)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()

            TabView(selection: $currentIndex) {
                ForEach(Array(previews.enumerated()), id: \.element.id) { index, item in
                    ZoomableScrollView {
                        Image(uiImage: loadedImages[item.poolIndex] ?? item.thumbnail)
                            .resizable()
                            .scaledToFit()
                    }
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .ignoresSafeArea()

            topGlassBar
        }
        .preferredColorScheme(.dark)
        .task(id: currentIndex) {
            await loadVisibleWindow(around: currentIndex)
        }
    }

    private var topGlassBar: some View {
        HStack {
            GlassCircleButton(systemImage: "xmark", accessibilityLabel: "关闭") {
                dismiss()
            }
            Spacer()
            if !previews.isEmpty {
                let safe = min(max(0, currentIndex), previews.count - 1)
                Text("\(safe + 1) / \(previews.count)")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .liquidGlass(in: Capsule())
            }
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    private func loadVisibleWindow(around center: Int) async {
        let targets = [center, center - 1, center + 1].filter { previews.indices.contains($0) }
        let keepPoolIndices = Set(
            (max(0, center - 3)...min(previews.count - 1, center + 3)).map { previews[$0].poolIndex }
        )
        loadedImages = loadedImages.filter { keepPoolIndices.contains($0.key) }

        for idx in targets {
            if Task.isCancelled { return }
            let poolIndex = previews[idx].poolIndex
            if loadedImages[poolIndex] != nil { continue }
            let store = frameStore
            let image: UIImage? = await Task.detached(priority: .userInitiated) {
                store.loadCGImage(at: poolIndex).map(UIImage.init(cgImage:))
            }.value
            if Task.isCancelled { return }
            if let image { loadedImages[poolIndex] = image }
        }
    }
}
