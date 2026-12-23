// SPDX-License-Identifier: AGPL-3.0-or-later
import UIKit

/// Provides light haptic feedback for key user actions.
@MainActor
final class FeedbackManager {

    static let shared = FeedbackManager()

    private let selectionGen    = UISelectionFeedbackGenerator()
    private let notificationGen = UINotificationFeedbackGenerator()

    var hapticsEnabled: Bool

    init(hapticsEnabled: Bool = true) {
        self.hapticsEnabled = hapticsEnabled
    }

    // MARK: - Public API

    /// Primes the selection haptic generator ahead of rapid interactions.
    func prepareSelection() {
        if hapticsEnabled { selectionGen.prepare() }
    }

    /// Selection-changed haptic feedback.
    func selection() {
        guard hapticsEnabled else { return }
        selectionGen.prepare()
        selectionGen.selectionChanged()
    }

    /// Success notification haptic feedback.
    func success() {
        guard hapticsEnabled else { return }
        notificationGen.prepare()
        notificationGen.notificationOccurred(.success)
    }

    /// Error notification haptic feedback.
    func error() {
        guard hapticsEnabled else { return }
        notificationGen.prepare()
        notificationGen.notificationOccurred(.error)
    }
}
