// SPDX-License-Identifier: AGPL-3.0-or-later
import UIKit

/// Provides light haptic feedback for key user actions.
@MainActor
final class FeedbackManager {

    private let selectionGen    = UISelectionFeedbackGenerator()
    private let notificationGen = UINotificationFeedbackGenerator()

    var hapticsEnabled: Bool

    init(hapticsEnabled: Bool = true) {
        self.hapticsEnabled = hapticsEnabled
        if hapticsEnabled {
            selectionGen.prepare()
            notificationGen.prepare()
        }
    }

    // MARK: - Public API

    /// Primes the selection haptic generator ahead of rapid interactions.
    func prepareSelection() {
        if hapticsEnabled { selectionGen.prepare() }
    }

    /// Selection-changed haptic feedback.
    func selection() {
        if hapticsEnabled { selectionGen.selectionChanged() }
    }

    /// Success notification haptic feedback.
    func success() {
        if hapticsEnabled { notificationGen.notificationOccurred(.success) }
    }

    /// Error notification haptic feedback.
    func error() {
        if hapticsEnabled { notificationGen.notificationOccurred(.error) }
    }
}
