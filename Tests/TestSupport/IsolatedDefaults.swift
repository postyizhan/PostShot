// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Creates isolated `UserDefaults` suites for deterministic tests and guarantees cleanup.
enum IsolatedDefaults {

    static func make(
        prefix: String = "com.postshot.test"
    ) -> (defaults: UserDefaults, cleanup: () -> Void) {
        let suiteName = "\(prefix).\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("Failed to create isolated UserDefaults suite: \(suiteName)")
        }
        return (defaults, { defaults.removePersistentDomain(forName: suiteName) })
    }

    static func withIsolatedDefaults<T>(
        prefix: String = "com.postshot.test",
        _ body: (UserDefaults) throws -> T
    ) rethrows -> T {
        let suite = make(prefix: prefix)
        defer { suite.cleanup() }
        return try body(suite.defaults)
    }
}
