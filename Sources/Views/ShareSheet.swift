// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import UIKit

/// Thin UIKit bridge for the system share sheet (`UIActivityViewController`).
/// Presented from the UI layer with the temporary file URL produced by `ImageExporter`.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var onComplete: ((UIActivity.ActivityType?, Bool, Error?) -> Void)? = nil

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { activityType, completed, _, error in
            DispatchQueue.main.async {
                onComplete?(activityType, completed, error)
            }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
