// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Identifiable wrapper so a tapped frame index can drive `.sheet(item:)`.
struct CapturePreviewItem: Identifiable {
    let index: Int
    var id: Int { index }
}

/// Full-screen dark frame inspector that streams full-resolution frames from `CaptureFrameStore`
/// on demand while showing immediate thumbnail placeholders and keeping memory bounded.
struct CaptureFramePreviewSheet: View {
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
        guard !previews.isEmpty else { return }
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
