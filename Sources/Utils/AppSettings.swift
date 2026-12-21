// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Combine
import CoreGraphics

/// Maps the three user-facing export format choices to `ImageExporter.ImageFormat`.
enum ExportFormat: String, CaseIterable, Identifiable, Codable {
    case png
    case heic
    case jpeg

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .png:  return "PNG 无损"
        case .heic: return "HEIC 省空间"
        case .jpeg: return "JPEG 高清"
        }
    }

    var shortName: String {
        switch self {
        case .png:  return "PNG"
        case .heic: return "HEIC"
        case .jpeg: return "JPEG"
        }
    }

    var fileExtension: String {
        switch self {
        case .png:  return "png"
        case .heic: return "heic"
        case .jpeg: return "jpg"
        }
    }

    var supportsQuality: Bool { self != .png }

    var imageFormat: ImageExporter.ImageFormat {
        switch self {
        case .png:  return .png
        case .heic: return .heic(quality: 0.85)
        case .jpeg: return .jpeg(quality: 0.9)
        }
    }

    func imageFormat(quality: Double) -> ImageExporter.ImageFormat {
        let clamped = min(max(quality, 0.1), 1.0)
        switch self {
        case .png:  return .png
        case .heic: return .heic(quality: CGFloat(clamped))
        case .jpeg: return .jpeg(quality: CGFloat(clamped))
        }
    }
}

/// Cleanup policy for source screenshots and temporary recording frames after export.
enum OriginalCleanupPolicy: String, CaseIterable, Identifiable, Codable {
    case keep
    case cleanAfterExport = "recentlyDeleted"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .keep:             return "保留原图"
        case .cleanAfterExport: return "导出后清理"
        }
    }

    var subtitle: String {
        switch self {
        case .keep:
            return "导出后保留相册中的原始截图与录屏临时帧缓存。"
        case .cleanAfterExport:
            return "相册拼图导出后提示将原图移入系统「最近删除」（需系统确认）；录屏导出后自动彻底清空临时帧缓存。"
        }
    }
}

/// Persistent app-wide preferences backed by `UserDefaults`.
///
/// Pass a custom `UserDefaults` for unit tests (e.g. `UserDefaults(suiteName: "test")`).
@MainActor
final class AppSettings: ObservableObject {

    private enum Keys {
        static let hasCompletedOnboarding     = "settings.hasCompletedOnboarding"
        static let deleteOriginalsAfterExport = "settings.deleteOriginalsAfterExport"
        static let saveStitchedOnShare        = "settings.saveStitchedOnShare"
        static let defaultExportFormat        = "settings.defaultExportFormat"
        static let soundEnabled               = "settings.soundEnabled"
        static let hapticsEnabled             = "settings.hapticsEnabled"
        static let exportQuality              = "settings.exportQuality"
        static let targetAlbumName            = "settings.targetAlbumName"
        static let originalCleanupPolicy      = "settings.originalCleanupPolicy"
        static let removeScrollIndicatorByDefault = "settings.removeScrollIndicatorByDefault"
        static let backgroundKeepAliveEnabled     = "settings.backgroundKeepAliveEnabled"
    }

    private let defaults: UserDefaults
    private var isSyncingCleanup = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.hasCompletedOnboarding     = defaults.bool(forKey: Keys.hasCompletedOnboarding)
        let legacyDeleteOriginals       = defaults.bool(forKey: Keys.deleteOriginalsAfterExport)
        self.saveStitchedOnShare        = defaults.bool(forKey: Keys.saveStitchedOnShare)
        let rawFormat = defaults.string(forKey: Keys.defaultExportFormat) ?? ""
        self.defaultExportFormat        = ExportFormat(rawValue: rawFormat) ?? .png
        // Bool defaults: sound and haptics are ON unless the user has explicitly turned them off.
        self.soundEnabled   = defaults.object(forKey: Keys.soundEnabled)   as? Bool ?? true
        self.hapticsEnabled = defaults.object(forKey: Keys.hapticsEnabled) as? Bool ?? true

        let storedQuality = defaults.object(forKey: Keys.exportQuality) != nil
            ? defaults.double(forKey: Keys.exportQuality)
            : 0.85
        self.exportQuality = Self.clampQuality(storedQuality)

        self.targetAlbumName = defaults.string(forKey: Keys.targetAlbumName) ?? ""

        let resolvedPolicy = Self.resolveInitialCleanupPolicy(
            defaults: defaults,
            legacyDeleteOriginals: legacyDeleteOriginals
        )
        self.originalCleanupPolicy = resolvedPolicy
        self.deleteOriginalsAfterExport = (resolvedPolicy != .keep)

        self.removeScrollIndicatorByDefault = defaults.object(forKey: Keys.removeScrollIndicatorByDefault) as? Bool ?? true
        self.backgroundKeepAliveEnabled     = defaults.object(forKey: Keys.backgroundKeepAliveEnabled) as? Bool ?? false
    }

    // MARK: - Published properties (each persists on write via didSet)

    @Published var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding) }
    }

    /// After saving or sharing, offer to move the source screenshots to Recently Deleted.
    @Published var deleteOriginalsAfterExport: Bool {
        didSet {
            defaults.set(deleteOriginalsAfterExport, forKey: Keys.deleteOriginalsAfterExport)
            syncPolicyFromDeleteFlag()
        }
    }

    /// When sharing, also save a copy to the photo album.
    @Published var saveStitchedOnShare: Bool {
        didSet { defaults.set(saveStitchedOnShare, forKey: Keys.saveStitchedOnShare) }
    }

    @Published var defaultExportFormat: ExportFormat {
        didSet { defaults.set(defaultExportFormat.rawValue, forKey: Keys.defaultExportFormat) }
    }

    /// Plays a brief cue when screen-recording broadcast becomes ready.
    @Published var soundEnabled: Bool {
        didSet { defaults.set(soundEnabled, forKey: Keys.soundEnabled) }
    }

    /// Triggers light haptic feedback for key user interactions.
    @Published var hapticsEnabled: Bool {
        didSet { defaults.set(hapticsEnabled, forKey: Keys.hapticsEnabled) }
    }

    @Published var exportQuality: Double {
        didSet {
            let clamped = Self.clampQuality(exportQuality)
            if exportQuality != clamped {
                exportQuality = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.exportQuality)
        }
    }

    @Published var targetAlbumName: String {
        didSet { defaults.set(targetAlbumName, forKey: Keys.targetAlbumName) }
    }

    var targetAlbumDisplayName: String {
        targetAlbumName.isEmpty ? "所有照片" : targetAlbumName
    }

    @Published var originalCleanupPolicy: OriginalCleanupPolicy {
        didSet {
            defaults.set(originalCleanupPolicy.rawValue, forKey: Keys.originalCleanupPolicy)
            syncDeleteFlagFromPolicy()
        }
    }

    @Published var removeScrollIndicatorByDefault: Bool {
        didSet { defaults.set(removeScrollIndicatorByDefault, forKey: Keys.removeScrollIndicatorByDefault) }
    }

    /// Keeps silent audio running continuously so recordings can start from Control Center in the background.
    @Published var backgroundKeepAliveEnabled: Bool {
        didSet { defaults.set(backgroundKeepAliveEnabled, forKey: Keys.backgroundKeepAliveEnabled) }
    }

    // MARK: - Helpers

    private func syncPolicyFromDeleteFlag() {
        guard !isSyncingCleanup else { return }
        isSyncingCleanup = true
        defer { isSyncingCleanup = false }
        if deleteOriginalsAfterExport {
            if originalCleanupPolicy == .keep {
                originalCleanupPolicy = .cleanAfterExport
            }
        } else if originalCleanupPolicy != .keep {
            originalCleanupPolicy = .keep
        }
    }

    private func syncDeleteFlagFromPolicy() {
        guard !isSyncingCleanup else { return }
        isSyncingCleanup = true
        defer { isSyncingCleanup = false }
        let shouldDelete = (originalCleanupPolicy != .keep)
        if deleteOriginalsAfterExport != shouldDelete {
            deleteOriginalsAfterExport = shouldDelete
        }
    }

    private static func clampQuality(_ value: Double) -> Double {
        min(max(value, 0.1), 1.0)
    }

    private static func resolveInitialCleanupPolicy(
        defaults: UserDefaults,
        legacyDeleteOriginals: Bool
    ) -> OriginalCleanupPolicy {
        if let rawPolicy = defaults.string(forKey: Keys.originalCleanupPolicy) {
            if rawPolicy == "immediateCacheOnly" {
                return .cleanAfterExport
            }
            if let parsed = OriginalCleanupPolicy(rawValue: rawPolicy) {
                return parsed
            }
        }
        return legacyDeleteOriginals ? .cleanAfterExport : .keep
    }
}
