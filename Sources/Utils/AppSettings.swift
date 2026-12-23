// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import Observation
import CoreGraphics

/// Maps the four user-facing export format choices to `ImageExporter.ImageFormat`.
enum ExportFormat: String, CaseIterable, Identifiable, Codable {
    case png
    case heic
    case jpeg
    case pdf

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .png:  return "PNG 无损"
        case .heic: return "HEIC 省空间"
        case .jpeg: return "JPEG 高清"
        case .pdf:  return "PDF 长文档"
        }
    }

    var shortName: String {
        switch self {
        case .png:  return "PNG"
        case .heic: return "HEIC"
        case .jpeg: return "JPEG"
        case .pdf:  return "PDF"
        }
    }

    var fileExtension: String {
        switch self {
        case .png:  return "png"
        case .heic: return "heic"
        case .jpeg: return "jpg"
        case .pdf:  return "pdf"
        }
    }

    var supportsQuality: Bool { self == .heic || self == .jpeg }
    var supportsPhotoLibrary: Bool { self != .pdf }

    var imageFormat: ImageExporter.ImageFormat {
        switch self {
        case .png:  return .png
        case .heic: return .heic(quality: 0.85)
        case .jpeg: return .jpeg(quality: 0.9)
        case .pdf:  return .pdf
        }
    }

    func imageFormat(quality: Double) -> ImageExporter.ImageFormat {
        let clamped = min(max(quality, 0.1), 1.0)
        switch self {
        case .png:  return .png
        case .heic: return .heic(quality: CGFloat(clamped))
        case .jpeg: return .jpeg(quality: CGFloat(clamped))
        case .pdf:  return .pdf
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
            return "导出后保留原始截图与录屏缓存。"
        case .cleanAfterExport:
            return "导出后提示将原图移入「最近删除」，并自动清理录屏缓存。"
        }
    }
}

/// Persistent app-wide preferences backed by `UserDefaults`.
///
/// Pass a custom `UserDefaults` for unit tests (e.g. `UserDefaults(suiteName: "test")`).
@MainActor
@Observable
final class AppSettings {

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
        static let beautifyCornerRadius           = "settings.beautifyCornerRadius"
        static let beautifyShadow                 = "settings.beautifyShadow"
        static let beautifyFrame                  = "settings.beautifyFrame"
        static let beautifyBackground             = "settings.beautifyBackground"
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var isSyncingCleanup = false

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

        let storedQuality = (defaults.object(forKey: Keys.exportQuality) as? NSNumber)?.doubleValue ?? 0.85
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
        self.beautifyPreferences            = Self.resolveInitialBeautifyPreferences(defaults: defaults)
    }

    // MARK: - Observable properties (each persists on write via didSet)

    var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding) }
    }

    /// After saving or sharing, offer to move the source screenshots to Recently Deleted.
    var deleteOriginalsAfterExport: Bool {
        didSet {
            defaults.set(deleteOriginalsAfterExport, forKey: Keys.deleteOriginalsAfterExport)
            syncPolicyFromDeleteFlag()
        }
    }

    /// When sharing, also save a copy to the photo album.
    var saveStitchedOnShare: Bool {
        didSet { defaults.set(saveStitchedOnShare, forKey: Keys.saveStitchedOnShare) }
    }

    var defaultExportFormat: ExportFormat {
        didSet { defaults.set(defaultExportFormat.rawValue, forKey: Keys.defaultExportFormat) }
    }

    /// Plays a brief cue when screen-recording broadcast becomes ready.
    var soundEnabled: Bool {
        didSet { defaults.set(soundEnabled, forKey: Keys.soundEnabled) }
    }

    /// Triggers light haptic feedback for key user interactions.
    var hapticsEnabled: Bool {
        didSet { defaults.set(hapticsEnabled, forKey: Keys.hapticsEnabled) }
    }

    var exportQuality: Double {
        didSet {
            let clamped = Self.clampQuality(exportQuality)
            if exportQuality != clamped {
                exportQuality = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.exportQuality)
        }
    }

    var targetAlbumName: String {
        didSet { defaults.set(targetAlbumName, forKey: Keys.targetAlbumName) }
    }

    var targetAlbumDisplayName: String {
        PhotoSaver.normalizedAlbumName(targetAlbumName) ?? "所有照片"
    }

    var originalCleanupPolicy: OriginalCleanupPolicy {
        didSet {
            defaults.set(originalCleanupPolicy.rawValue, forKey: Keys.originalCleanupPolicy)
            syncDeleteFlagFromPolicy()
        }
    }

    var removeScrollIndicatorByDefault: Bool {
        didSet { defaults.set(removeScrollIndicatorByDefault, forKey: Keys.removeScrollIndicatorByDefault) }
    }

    /// Keeps silent audio running continuously so recordings can start from Control Center in the background.
    var backgroundKeepAliveEnabled: Bool {
        didSet { defaults.set(backgroundKeepAliveEnabled, forKey: Keys.backgroundKeepAliveEnabled) }
    }

    /// Last-confirmed editor beautify style applied to new editor sessions.
    var beautifyPreferences: EditorBeautifyPreferences {
        didSet {
            let rawRadius = beautifyPreferences.cornerRadius
            let safeRadius = rawRadius.isFinite ? max(0, rawRadius) : 0
            defaults.set(Double(safeRadius), forKey: Keys.beautifyCornerRadius)
            defaults.set(beautifyPreferences.shadow, forKey: Keys.beautifyShadow)
            defaults.set(beautifyPreferences.frame, forKey: Keys.beautifyFrame)
            defaults.set(beautifyPreferences.background.rawValue, forKey: Keys.beautifyBackground)
        }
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
        guard value.isFinite else { return 0.85 }
        return min(max(value, 0.1), 1.0)
    }

    private static func resolveInitialBeautifyPreferences(defaults: UserDefaults) -> EditorBeautifyPreferences {
        guard defaults.object(forKey: Keys.beautifyCornerRadius) != nil else {
            return .defaultPreset
        }
        let storedRadius = (defaults.object(forKey: Keys.beautifyCornerRadius) as? NSNumber)?.doubleValue ?? 0
        let radius = storedRadius.isFinite ? max(0, CGFloat(storedRadius)) : 0
        let shadow = defaults.bool(forKey: Keys.beautifyShadow)
        let frame = defaults.bool(forKey: Keys.beautifyFrame)
        let rawBackground = defaults.string(forKey: Keys.beautifyBackground) ?? ""
        let background = EditorMarkupState.BeautifyBackground(rawValue: rawBackground) ?? .auto
        return EditorBeautifyPreferences(
            cornerRadius: radius,
            shadow: shadow,
            frame: frame,
            background: background
        )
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
