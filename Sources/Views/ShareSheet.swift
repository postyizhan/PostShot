// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

/// Thin UIKit bridge for the system share sheet (`UIActivityViewController`).
/// Presented from the UI layer with the temporary file URL produced by `ImageExporter`.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var onComplete: ((UIActivity.ActivityType?, Bool, Error?) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(onComplete: onComplete)
    }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        let coordinator = context.coordinator
        controller.completionWithItemsHandler = { activityType, completed, _, error in
            DispatchQueue.main.async {
                coordinator.onComplete?(activityType, completed, error)
            }
        }
        configurePopoverAnchorIfNeeded(for: controller)
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {
        context.coordinator.onComplete = onComplete
        configurePopoverAnchorIfNeeded(for: controller)
    }

    private func configurePopoverAnchorIfNeeded(for controller: UIActivityViewController) {
        guard let popover = controller.popoverPresentationController,
              popover.sourceView == nil,
              popover.barButtonItem == nil else { return }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        guard let anchorView = activeScene?.keyWindow?.rootViewController?.view
            ?? activeScene?.windows.first?.rootViewController?.view else { return }
        popover.sourceView = anchorView
        popover.sourceRect = CGRect(x: anchorView.bounds.midX, y: anchorView.bounds.midY, width: 1, height: 1)
        popover.permittedArrowDirections = []
    }

    final class Coordinator {
        var onComplete: ((UIActivity.ActivityType?, Bool, Error?) -> Void)?

        init(onComplete: ((UIActivity.ActivityType?, Bool, Error?) -> Void)?) {
            self.onComplete = onComplete
        }
    }
}
