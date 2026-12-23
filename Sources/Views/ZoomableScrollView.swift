// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

/// Tracks the visible normalized center `(0...1)` of `ZoomableScrollView` without triggering SwiftUI re-renders.
final class ZoomViewportTracker {
    var normalizedCenter = CGPoint(x: 0.5, y: 0.5)
}

/// A `UIScrollView`-backed container that provides pinch-to-zoom and free scrolling around
/// arbitrarily tall content. Double-tapping toggles between 1× and 2.2× with the tap point
/// as the zoom center. Supports dynamic 2-finger pan mode while a drawing tool is active.
struct ZoomableScrollView<Content: View>: UIViewRepresentable {
    private let content: Content
    /// Scale to jump to on a double-tap. 1.0 ↔ zoomedScale.
    var zoomedScale: CGFloat = 2.2
    /// Optional content identity used to reset zoom when swapping displayed images.
    var contentID: AnyHashable? = nil
    /// When true, pan requires 2 touches so single-finger drawing gestures pass to content.
    var isDrawingActive: Bool = false
    /// Controls whether double-tap zoom is enabled.
    var isDoubleTapZoomEnabled: Bool = true
    /// Optional tracker updated with the viewport's normalized center on scroll/zoom.
    var viewportTracker: ZoomViewportTracker? = nil
    /// Called when scrolling or pinching begins so any uncommitted 1-finger stroke can cancel.
    var onScrollOrZoomBegan: (() -> Void)? = nil
    /// Optional single-tap callback, deferred until double-tap fails.
    var onSingleTap: (() -> Void)? = nil

    init(
        zoomedScale: CGFloat = 2.2,
        contentID: AnyHashable? = nil,
        isDrawingActive: Bool = false,
        isDoubleTapZoomEnabled: Bool = true,
        viewportTracker: ZoomViewportTracker? = nil,
        onScrollOrZoomBegan: (() -> Void)? = nil,
        onSingleTap: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.zoomedScale = zoomedScale
        self.contentID = contentID
        self.isDrawingActive = isDrawingActive
        self.isDoubleTapZoomEnabled = isDoubleTapZoomEnabled
        self.viewportTracker = viewportTracker
        self.onScrollOrZoomBegan = onScrollOrZoomBegan
        self.onSingleTap = onSingleTap
        self.content = content()
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = CenteringScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 6.0
        scrollView.bouncesZoom = true
        scrollView.showsVerticalScrollIndicator = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.onLayout = { [weak coordinator = context.coordinator] view in
            coordinator?.handleLayoutChange(in: view)
        }

        let hosting = context.coordinator.hostingController
        hosting.sizingOptions = .intrinsicContentSize
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        hosting.view.backgroundColor = .clear
        scrollView.addSubview(hosting.view)

        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            hosting.view.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
        ])

        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        context.coordinator.doubleTapRecognizer = doubleTap

        let singleTap = UITapGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.handleSingleTap(_:))
        )
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(singleTap)
        context.coordinator.singleTapRecognizer = singleTap

        applyTouchPolicy(to: scrollView, coordinator: context.coordinator)
        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.hostingController.rootView = content
        coordinator.zoomedScale = zoomedScale
        coordinator.viewportTracker = viewportTracker
        coordinator.onScrollOrZoomBegan = onScrollOrZoomBegan
        coordinator.onSingleTap = onSingleTap
        if coordinator.lastContentID != contentID {
            coordinator.lastContentID = contentID
            coordinator.resetZoom(in: scrollView)
        }
        applyTouchPolicy(to: scrollView, coordinator: coordinator)
        coordinator.updateContentInset(in: scrollView)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            hostingController: UIHostingController(rootView: content),
            zoomedScale: zoomedScale,
            contentID: contentID,
            viewportTracker: viewportTracker,
            onScrollOrZoomBegan: onScrollOrZoomBegan,
            onSingleTap: onSingleTap
        )
    }

    private func applyTouchPolicy(to scrollView: UIScrollView, coordinator: Coordinator) {
        let targetPanTouches = isDrawingActive ? 2 : 1
        if scrollView.panGestureRecognizer.minimumNumberOfTouches != targetPanTouches {
            scrollView.panGestureRecognizer.minimumNumberOfTouches = targetPanTouches
        }
        let shouldDelay = !isDrawingActive
        if scrollView.delaysContentTouches != shouldDelay {
            scrollView.delaysContentTouches = shouldDelay
        }
        if !scrollView.canCancelContentTouches {
            scrollView.canCancelContentTouches = true
        }
        let enableDoubleTap = !isDrawingActive && isDoubleTapZoomEnabled
        if coordinator.doubleTapRecognizer?.isEnabled != enableDoubleTap {
            coordinator.doubleTapRecognizer?.isEnabled = enableDoubleTap
        }
        let enableSingleTap = !isDrawingActive && (onSingleTap != nil)
        if coordinator.singleTapRecognizer?.isEnabled != enableSingleTap {
            coordinator.singleTapRecognizer?.isEnabled = enableSingleTap
        }
    }

    private final class CenteringScrollView: UIScrollView {
        var onLayout: ((UIScrollView) -> Void)?

        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?(self)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        let hostingController: UIHostingController<Content>
        var zoomedScale: CGFloat
        var lastContentID: AnyHashable?
        private var lastUnscaledSize: CGSize = .zero
        weak var viewportTracker: ZoomViewportTracker?
        var onScrollOrZoomBegan: (() -> Void)?
        var onSingleTap: (() -> Void)?
        weak var doubleTapRecognizer: UITapGestureRecognizer?
        weak var singleTapRecognizer: UITapGestureRecognizer?

        init(
            hostingController: UIHostingController<Content>,
            zoomedScale: CGFloat,
            contentID: AnyHashable?,
            viewportTracker: ZoomViewportTracker?,
            onScrollOrZoomBegan: (() -> Void)?,
            onSingleTap: (() -> Void)?
        ) {
            self.hostingController = hostingController
            self.zoomedScale = zoomedScale
            self.lastContentID = contentID
            self.viewportTracker = viewportTracker
            self.onScrollOrZoomBegan = onScrollOrZoomBegan
            self.onSingleTap = onSingleTap
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            hostingController.view
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            onScrollOrZoomBegan?()
        }

        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
            onScrollOrZoomBegan?()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            updateViewportCenter(in: scrollView)
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            updateContentInset(in: scrollView)
            updateViewportCenter(in: scrollView)
        }

        func handleLayoutChange(in scrollView: UIScrollView) {
            let unscaledSize = hostingController.view.bounds.size
            if lastUnscaledSize.width > 1, lastUnscaledSize.height > 1,
               unscaledSize.width > 1, unscaledSize.height > 1,
               scrollView.zoomScale > 1.01 {
                let widthChanged = abs(unscaledSize.width - lastUnscaledSize.width) / lastUnscaledSize.width > 0.2
                let heightChanged = abs(unscaledSize.height - lastUnscaledSize.height) / lastUnscaledSize.height > 0.2
                if widthChanged || heightChanged {
                    resetZoom(in: scrollView)
                }
            }
            if unscaledSize.width > 1 && unscaledSize.height > 1 {
                lastUnscaledSize = unscaledSize
            }
            updateContentInset(in: scrollView)
            updateViewportCenter(in: scrollView)
        }

        func resetZoom(in scrollView: UIScrollView) {
            if scrollView.zoomScale != 1.0 {
                scrollView.setZoomScale(1.0, animated: false)
            }
            scrollView.setContentOffset(.zero, animated: false)
            updateContentInset(in: scrollView)
        }

        func updateContentInset(in scrollView: UIScrollView) {
            let boundsSize = scrollView.bounds.size
            let contentSize = scrollView.contentSize
            guard boundsSize.width > 1, boundsSize.height > 1,
                  contentSize.width > 1, contentSize.height > 1 else { return }
            let horizontalInset = max(0, (boundsSize.width - contentSize.width) * 0.5)
            let verticalInset = max(0, (boundsSize.height - contentSize.height) * 0.5)
            let target = UIEdgeInsets(
                top: verticalInset, left: horizontalInset,
                bottom: verticalInset, right: horizontalInset
            )
            let current = scrollView.contentInset
            if abs(current.top - target.top) > 0.5
                || abs(current.left - target.left) > 0.5
                || abs(current.bottom - target.bottom) > 0.5
                || abs(current.right - target.right) > 0.5 {
                scrollView.contentInset = target
                if verticalInset > 0, !scrollView.isDragging, !scrollView.isDecelerating, !scrollView.isZooming {
                    scrollView.contentOffset.y = -verticalInset
                }
            }
        }

        private func updateViewportCenter(in scrollView: UIScrollView) {
            guard let tracker = viewportTracker else { return }
            let viewBounds = hostingController.view.bounds
            let contentW = max(1, viewBounds.width)
            let contentH = max(1, viewBounds.height)
            let visibleCenter = CGPoint(
                x: scrollView.contentOffset.x + scrollView.bounds.width * 0.5,
                y: scrollView.contentOffset.y + scrollView.bounds.height * 0.5
            )
            let centerInContent = scrollView.convert(visibleCenter, to: hostingController.view)
            let cx = (centerInContent.x - viewBounds.minX) / contentW
            let cy = (centerInContent.y - viewBounds.minY) / contentH
            tracker.normalizedCenter = CGPoint(
                x: min(0.94, max(0.06, cx)),
                y: min(0.94, max(0.06, cy))
            )
        }

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            onSingleTap?()
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView = gesture.view as? UIScrollView else { return }
            if scrollView.zoomScale > 1.01 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let point = gesture.location(in: hostingController.view)
                let scale = zoomedScale
                let w = scrollView.bounds.width / scale
                let h = scrollView.bounds.height / scale
                let zoomRect = CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
                scrollView.zoom(to: zoomRect, animated: true)
            }
        }
    }
}
