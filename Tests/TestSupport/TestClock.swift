// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Thread-safe deterministic clock for unit tests.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TimeInterval

    init(_ initial: TimeInterval = 10.0) {
        self.value = initial
    }

    var now: TimeInterval {
        lock.withLock { value }
    }

    func advance(by delta: TimeInterval) {
        lock.withLock { value += delta }
    }
}
