// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Horizontal filmstrip of captured frame thumbnails. In live mode only the most recent
/// frames are rendered and the strip follows the newest frame as it arrives.
struct CaptureFrameStrip: View {
    let previews: [FrameBridgeServer.CapturedPreview]
    var thumbHeight: CGFloat = 96
    var liveWindow: Int? = nil
    var zoomNamespace: Namespace.ID? = nil
    let onTap: (Int) -> Void

    @State private var scrolledID: UUID?

    private var visible: [(offset: Int, element: FrameBridgeServer.CapturedPreview)] {
        let start = liveWindow.map { max(0, previews.count - max(0, $0)) } ?? 0
        return (start..<previews.count).map { (offset: $0, element: previews[$0]) }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(visible, id: \.element.id) { item in
                    thumb(item.element, index: item.offset)
                        .id(item.element.id)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 2)
        }
        .scrollPosition(id: $scrolledID, anchor: .trailing)
        .frame(height: thumbHeight)
        .onChange(of: previews.count) {
            guard liveWindow != nil, let last = previews.last else { return }
            withAnimation(AppleMotion.smooth) { scrolledID = last.id }
        }
    }

    private func thumb(_ preview: FrameBridgeServer.CapturedPreview, index: Int) -> some View {
        let size = preview.thumbnail.size
        let aspect = size.height > 0 ? size.width / size.height : 0.46
        return Button { onTap(index) } label: {
            Image(uiImage: preview.thumbnail)
                .resizable()
                .scaledToFill()
                .frame(width: thumbHeight * aspect, height: thumbHeight)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                )
        }
        .buttonStyle(AppleTactileButtonStyle())
        .modifier(OptionalMatchedTransitionSource(id: preview.id, namespace: zoomNamespace))
        .accessibilityLabel("第 \(index + 1) 帧")
    }
}

private struct OptionalMatchedTransitionSource: ViewModifier {
    let id: UUID
    let namespace: Namespace.ID?

    func body(content: Content) -> some View {
        if let namespace {
            content.matchedTransitionSource(id: id, in: namespace)
        } else {
            content
        }
    }
}

/// Summary card shown after a recording ends (or when returning from the editor):
/// filmstrip + continue / discard, or a friendly hint when too few frames were captured.
struct CaptureLastRecordingCard: View {
    let previews: [FrameBridgeServer.CapturedPreview]
    var zoomNamespace: Namespace.ID? = nil
    @Binding var showDiscardConfirm: Bool
    let onPreview: (Int) -> Void
    let onContinue: () -> Void
    let onDiscard: () -> Void
    let onConfirmDiscard: () -> Void

    private var hasEnoughFrames: Bool { previews.count >= CaptureStudioState.minimumStitchFrames }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("上次录制").font(.headline)
                Spacer()
                Text("\(previews.count) 帧")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            if hasEnoughFrames { readyContent } else { insufficientContent }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .appleCard()
    }

    private var readyContent: some View {
        VStack(spacing: 14) {
            CaptureFrameStrip(
                previews: previews,
                thumbHeight: 120,
                zoomNamespace: zoomNamespace,
                onTap: onPreview
            )
            HStack(spacing: 10) {
                Button("丢弃", action: onDiscard)
                    .buttonStyle(AppleSecondaryButtonStyle())
                    .confirmationDialog("丢弃这次录制？", isPresented: $showDiscardConfirm, titleVisibility: .visible) {
                        Button("丢弃 \(previews.count) 帧", role: .destructive, action: onConfirmDiscard)
                        Button("取消", role: .cancel) {}
                    }
                Button(action: onContinue) {
                    Label("继续编辑", systemImage: "arrow.right")
                }
                .buttonStyle(ApplePrimaryButtonStyle())
            }
        }
    }

    private var insufficientContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label {
                Text("没采到足够的画面，试着切到目标 App 后再慢一点滚动。")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            .font(.subheadline)
            Button("知道了", action: onDiscard)
                .buttonStyle(AppleSecondaryButtonStyle())
        }
    }
}
