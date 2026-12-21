// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Horizontal filmstrip of captured frame thumbnails. In live mode only the most recent
/// frames are rendered and the strip follows the newest frame as it arrives.
struct CaptureFrameStrip: View {
    let previews: [FrameBridgeServer.CapturedPreview]
    var thumbHeight: CGFloat = 96
    var liveWindow: Int? = nil
    let onTap: (Int) -> Void

    private var visible: [(offset: Int, element: FrameBridgeServer.CapturedPreview)] {
        let all = Array(previews.enumerated()).map { (offset: $0.offset, element: $0.element) }
        guard let liveWindow else { return all }
        return Array(all.suffix(liveWindow))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(visible, id: \.element.id) { item in
                        thumb(item.element, index: item.offset)
                            .id(item.element.id)
                    }
                }
                .padding(.horizontal, 2)
            }
            .frame(height: thumbHeight)
            .onChange(of: previews.count) { _ in
                guard liveWindow != nil, let last = previews.last else { return }
                withAnimation(AppleMotion.smooth) { proxy.scrollTo(last.id, anchor: .trailing) }
            }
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
        .accessibilityLabel("第 \(index + 1) 帧")
    }
}

/// Summary card shown after a recording ends (or when returning from the editor):
/// filmstrip + continue / discard, or a friendly hint when too few frames were captured.
struct CaptureLastRecordingCard: View {
    let previews: [FrameBridgeServer.CapturedPreview]
    let onPreview: (Int) -> Void
    let onContinue: () -> Void
    let onDiscard: () -> Void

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
            CaptureFrameStrip(previews: previews, thumbHeight: 120, onTap: onPreview)
            HStack(spacing: 10) {
                Button("丢弃", action: onDiscard)
                    .buttonStyle(AppleSecondaryButtonStyle())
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
