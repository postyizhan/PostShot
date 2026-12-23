// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

/// Dark Apple Photos-style full-screen viewer for inspecting individual screenshots
/// with paging, pinch-zoom, and optional deletion.
struct SingleImagePreviewView: View {
    let initialIndex: Int
    let images: [SelectedImage]
    var onDelete: ((Int) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var currentIndex: Int
    @State private var showDeleteConfirm = false

    init(initialIndex: Int, images: [SelectedImage], onDelete: ((Int) -> Void)? = nil) {
        self.initialIndex = initialIndex
        self.images = images
        self.onDelete = onDelete
        let clamped = images.isEmpty ? 0 : min(max(0, initialIndex), images.count - 1)
        self._currentIndex = State(initialValue: clamped)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()

            TabView(selection: $currentIndex) {
                ForEach(Array(images.enumerated()), id: \.element.id) { index, img in
                    ZoomableScrollView(contentID: img.id) {
                        Image(uiImage: resolvedImage(for: img))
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
        .onChange(of: images.count) { _, count in
            if count == 0 {
                dismiss()
            } else if currentIndex >= count {
                currentIndex = count - 1
            }
        }
    }

    // MARK: - Overlay

    private var topGlassBar: some View {
        HStack {
            GlassCircleButton(systemImage: "xmark", accessibilityLabel: "关闭") {
                dismiss()
            }

            Spacer()

            if !images.isEmpty {
                Text(pageTitle)
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .liquidGlass(in: Capsule())
            }

            Spacer()

            if onDelete != nil {
                GlassCircleButton(
                    systemImage: "trash",
                    accessibilityLabel: "删除此图片",
                    tint: .red
                ) {
                    showDeleteConfirm = true
                }
                .confirmationDialog("删除这张截图？", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
                    Button("删除截图", role: .destructive) { performDelete() }
                    Button("取消", role: .cancel) {}
                }
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
    }

    // MARK: - Helpers

    private var pageTitle: String {
        guard !images.isEmpty else { return "" }
        let safeIndex = min(max(0, currentIndex), images.count - 1)
        return "\(safeIndex + 1) / \(images.count)"
    }

    private func resolvedImage(for item: SelectedImage) -> UIImage {
        item.cgImage.width > 1 ? UIImage(cgImage: item.cgImage) : item.thumbnail
    }

    private func performDelete() {
        guard images.indices.contains(currentIndex) else { return }
        let idx = currentIndex
        onDelete?(idx)
        if images.count <= 1 {
            dismiss()
        } else if currentIndex >= images.count - 1 {
            currentIndex = max(0, images.count - 2)
        }
    }
}
