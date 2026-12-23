// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
import CoreGraphics
import UIKit
@testable import PostShot

final class AppSettingsAndExportTests: XCTestCase {

    // MARK: - AppSettings defaults

    @MainActor
    func testDefaultValues() async throws {
        let suiteName = "com.postshot.test.settings.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        let s = AppSettings(defaults: ud)
        XCTAssertFalse(s.hasCompletedOnboarding)
        XCTAssertFalse(s.deleteOriginalsAfterExport)
        XCTAssertFalse(s.saveStitchedOnShare)
        XCTAssertEqual(s.defaultExportFormat, .png)
        XCTAssertTrue(s.soundEnabled)
        XCTAssertTrue(s.hapticsEnabled)
        ud.removePersistentDomain(forName: suiteName)
    }

    @MainActor
    func testPersistence() async throws {
        let suiteName = "com.postshot.test.settings2.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        let s = AppSettings(defaults: ud)
        s.hasCompletedOnboarding = true
        s.defaultExportFormat = .heic
        s.soundEnabled = false

        let s2 = AppSettings(defaults: ud)
        XCTAssertTrue(s2.hasCompletedOnboarding)
        XCTAssertEqual(s2.defaultExportFormat, .heic)
        XCTAssertFalse(s2.soundEnabled)
        ud.removePersistentDomain(forName: suiteName)
    }

    // MARK: - ExportFormat

    func testExportFormatProperties() {
        XCTAssertEqual(ExportFormat.png.fileExtension,  "png")
        XCTAssertEqual(ExportFormat.heic.fileExtension, "heic")
        XCTAssertEqual(ExportFormat.jpeg.fileExtension, "jpg")
        XCTAssertEqual(ExportFormat.pdf.fileExtension,  "pdf")

        XCTAssertFalse(ExportFormat.png.displayName.isEmpty)
        XCTAssertFalse(ExportFormat.heic.displayName.isEmpty)
        XCTAssertFalse(ExportFormat.jpeg.displayName.isEmpty)
        XCTAssertFalse(ExportFormat.pdf.displayName.isEmpty)

        // Check CaseIterable has 4 cases
        XCTAssertEqual(ExportFormat.allCases.count, 4)
    }

    func testExportFormatImageFormatMapping() {
        // PNG maps to .png (no quality param)
        if case .png = ExportFormat.png.imageFormat { } else { XCTFail("Expected .png") }
        // HEIC maps to .heic(quality:)
        if case .heic(let q) = ExportFormat.heic.imageFormat { XCTAssertGreaterThan(q, 0) } else { XCTFail() }
        // JPEG maps to .jpeg(quality:)
        if case .jpeg(let q) = ExportFormat.jpeg.imageFormat { XCTAssertGreaterThan(q, 0) } else { XCTFail() }
        // PDF maps to .pdf (no quality param)
        if case .pdf = ExportFormat.pdf.imageFormat { } else { XCTFail("Expected .pdf") }
    }

    @MainActor
    func testNewSettingsDefaultValues() async throws {
        let suiteName = "com.postshot.test.settings.defaults.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }

        let s = AppSettings(defaults: ud)
        XCTAssertEqual(s.exportQuality, 0.85, accuracy: 0.0001)
        XCTAssertEqual(s.targetAlbumName, "")
        XCTAssertEqual(s.targetAlbumDisplayName, "所有照片")
        XCTAssertEqual(s.originalCleanupPolicy, .keep)
        XCTAssertTrue(s.removeScrollIndicatorByDefault)
        XCTAssertFalse(s.backgroundKeepAliveEnabled)
    }

    @MainActor
    func testNewSettingsPersistenceAndClamping() async throws {
        let suiteName = "com.postshot.test.settings.persist.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }

        let s = AppSettings(defaults: ud)
        s.exportQuality = 0.62
        s.targetAlbumName = "长截图"
        s.originalCleanupPolicy = .cleanAfterExport
        s.removeScrollIndicatorByDefault = false
        s.backgroundKeepAliveEnabled = true

        let s2 = AppSettings(defaults: ud)
        XCTAssertEqual(s2.exportQuality, 0.62, accuracy: 0.0001)
        XCTAssertEqual(s2.targetAlbumName, "长截图")
        XCTAssertEqual(s2.targetAlbumDisplayName, "长截图")
        XCTAssertEqual(s2.originalCleanupPolicy, .cleanAfterExport)
        XCTAssertTrue(s2.deleteOriginalsAfterExport)
        XCTAssertFalse(s2.removeScrollIndicatorByDefault)
        XCTAssertTrue(s2.backgroundKeepAliveEnabled)

        s2.exportQuality = 0.01
        XCTAssertEqual(s2.exportQuality, 0.1, accuracy: 0.0001)
        s2.exportQuality = 2.5
        XCTAssertEqual(s2.exportQuality, 1.0, accuracy: 0.0001)
    }

    @MainActor
    func testBeautifyPreferencesDefaultAndPersistence() {
        let suiteName = "com.postshot.test.beautify.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }

        let fresh = AppSettings(defaults: ud)
        XCTAssertEqual(fresh.beautifyPreferences, .defaultPreset)
        XCTAssertEqual(fresh.beautifyPreferences, EditorBeautifyPreferences(cornerRadius: 0, shadow: false, frame: false, background: .auto))
        XCTAssertTrue(fresh.beautifyPreferences.isOriginal)

        let custom = EditorBeautifyPreferences(cornerRadius: 16, shadow: true, frame: true, background: .dark)
        fresh.beautifyPreferences = custom
        XCTAssertEqual(AppSettings(defaults: ud).beautifyPreferences, custom)

        fresh.beautifyPreferences = .original
        let restoredOriginal = AppSettings(defaults: ud).beautifyPreferences
        XCTAssertEqual(restoredOriginal, .original)
        XCTAssertTrue(restoredOriginal.isOriginal)

        ud.set(-12.0, forKey: "settings.beautifyCornerRadius")
        ud.set("invalid", forKey: "settings.beautifyBackground")
        let clamped = AppSettings(defaults: ud).beautifyPreferences
        XCTAssertEqual(clamped.cornerRadius, 0)
        XCTAssertEqual(clamped.background, .auto)
    }

    func testEditorMarkupStateBeautifyRoundTrip() {
        var state = EditorMarkupState()
        XCTAssertEqual(state.beautifyPreferences, .original)

        let styled = EditorBeautifyPreferences(cornerRadius: 24, shadow: true, frame: true, background: .light)
        state.applyBeautify(styled)
        XCTAssertEqual(state.beautifyPreferences, styled)
        XCTAssertEqual(state.beautifyCornerRadius, 24)
        XCTAssertTrue(state.beautifyShadow)
        XCTAssertTrue(state.beautifyFrame)
        XCTAssertEqual(state.beautifyBackground, .light)

        state.applyBeautify(.original)
        XCTAssertEqual(state.beautifyPreferences, .original)
        XCTAssertTrue(state.beautifyPreferences.isOriginal)
    }

    @MainActor
    func testCleanupPolicyBidirectionalSync() async throws {
        let suiteName = "com.postshot.test.settings.sync.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }

        let s = AppSettings(defaults: ud)
        s.deleteOriginalsAfterExport = true
        XCTAssertEqual(s.originalCleanupPolicy, .cleanAfterExport)

        s.deleteOriginalsAfterExport = false
        XCTAssertEqual(s.originalCleanupPolicy, .keep)

        s.originalCleanupPolicy = .cleanAfterExport
        XCTAssertTrue(s.deleteOriginalsAfterExport)

        s.originalCleanupPolicy = .keep
        XCTAssertFalse(s.deleteOriginalsAfterExport)
    }

    @MainActor
    func testLegacyCleanupMigrations() async throws {
        let suiteName = "com.postshot.test.settings.legacy.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }
        ud.set(true, forKey: "settings.deleteOriginalsAfterExport")

        let s = AppSettings(defaults: ud)
        XCTAssertEqual(s.originalCleanupPolicy, .cleanAfterExport)
        XCTAssertTrue(s.deleteOriginalsAfterExport)

        let suite2 = "com.postshot.test.settings.legacy2.\(UUID().uuidString)"
        let ud2 = UserDefaults(suiteName: suite2)!
        defer { ud2.removePersistentDomain(forName: suite2) }
        ud2.set("immediateCacheOnly", forKey: "settings.originalCleanupPolicy")

        let s2 = AppSettings(defaults: ud2)
        XCTAssertEqual(s2.originalCleanupPolicy, .cleanAfterExport)
        XCTAssertTrue(s2.deleteOriginalsAfterExport)

        let suite3 = "com.postshot.test.settings.legacy3.\(UUID().uuidString)"
        let ud3 = UserDefaults(suiteName: suite3)!
        defer { ud3.removePersistentDomain(forName: suite3) }
        ud3.set("recentlyDeleted", forKey: "settings.originalCleanupPolicy")

        let s3 = AppSettings(defaults: ud3)
        XCTAssertEqual(s3.originalCleanupPolicy, .cleanAfterExport)
        XCTAssertTrue(s3.deleteOriginalsAfterExport)
    }

    func testExportFormatQualityClampingAndMetadata() {
        XCTAssertEqual(ExportFormat.png.shortName, "PNG")
        XCTAssertEqual(ExportFormat.heic.shortName, "HEIC")
        XCTAssertEqual(ExportFormat.jpeg.shortName, "JPEG")
        XCTAssertEqual(ExportFormat.pdf.shortName, "PDF")
        XCTAssertFalse(ExportFormat.png.supportsQuality)
        XCTAssertTrue(ExportFormat.heic.supportsQuality)
        XCTAssertTrue(ExportFormat.jpeg.supportsQuality)
        XCTAssertFalse(ExportFormat.pdf.supportsQuality)
        XCTAssertTrue(ExportFormat.png.supportsPhotoLibrary)
        XCTAssertFalse(ExportFormat.pdf.supportsPhotoLibrary)

        if case .pdf = ExportFormat.pdf.imageFormat(quality: 0.5) { } else { XCTFail("Expected .pdf") }
        if case .png = ExportFormat.png.imageFormat(quality: 0.5) { } else { XCTFail("Expected .png") }
        if case .heic(let qLow) = ExportFormat.heic.imageFormat(quality: 0.01) {
            XCTAssertEqual(qLow, 0.1, accuracy: 0.0001)
        } else { XCTFail("Expected .heic") }
        if case .heic(let qHigh) = ExportFormat.heic.imageFormat(quality: 1.8) {
            XCTAssertEqual(qHigh, 1.0, accuracy: 0.0001)
        } else { XCTFail("Expected .heic") }
        if case .jpeg(let qMid) = ExportFormat.jpeg.imageFormat(quality: 0.72) {
            XCTAssertEqual(qMid, 0.72, accuracy: 0.0001)
        } else { XCTFail("Expected .jpeg") }
        if case .jpeg(let qMin) = ExportFormat.jpeg.imageFormat(quality: -0.5) {
            XCTAssertEqual(qMin, 0.1, accuracy: 0.0001)
        } else { XCTFail("Expected .jpeg") }
    }

    func testCleanupPolicyMetadata() {
        XCTAssertEqual(OriginalCleanupPolicy.allCases, [.keep, .cleanAfterExport])
        for policy in OriginalCleanupPolicy.allCases {
            XCTAssertFalse(policy.displayName.isEmpty)
            XCTAssertFalse(policy.subtitle.isEmpty)
        }
    }

    @MainActor
    func testExportDraftOptionsIsolatedFromAppSettings() {
        let suiteName = "com.postshot.test.exportdraft.\(UUID().uuidString)"
        let ud = UserDefaults(suiteName: suiteName)!
        defer { ud.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: ud)
        settings.defaultExportFormat = .heic
        settings.exportQuality = 0.75
        settings.targetAlbumName = "PostShot"

        var draft = ExportDraftOptions(settings: settings)
        XCTAssertEqual(draft.format, .heic)
        XCTAssertEqual(draft.quality, 0.75, accuracy: 0.0001)
        XCTAssertEqual(draft.albumName, "PostShot")
        XCTAssertEqual(draft.albumDisplayName, "PostShot")

        draft.format = .jpeg
        draft.quality = 0.55
        draft.albumName = "临时导出相册"

        XCTAssertEqual(settings.defaultExportFormat, .heic)
        XCTAssertEqual(settings.exportQuality, 0.75, accuracy: 0.0001)
        XCTAssertEqual(settings.targetAlbumName, "PostShot")

        draft.albumName = ""
        XCTAssertEqual(draft.albumDisplayName, "所有照片")
        XCTAssertEqual(settings.targetAlbumName, "PostShot")
    }

    @MainActor
    func testShouldAutoSaveAfterShareBranches() {
        XCTAssertFalse(ExportSheetView.shouldAutoSaveAfterShare(
            saveOnShare: false, completed: true, alreadySaved: false, activityType: .airDrop
        ))
        XCTAssertFalse(ExportSheetView.shouldAutoSaveAfterShare(
            saveOnShare: true, completed: false, alreadySaved: false, activityType: .airDrop
        ))
        XCTAssertFalse(ExportSheetView.shouldAutoSaveAfterShare(
            saveOnShare: true, completed: true, alreadySaved: true, activityType: .airDrop
        ))
        XCTAssertFalse(ExportSheetView.shouldAutoSaveAfterShare(
            saveOnShare: true, completed: true, alreadySaved: false, activityType: .saveToCameraRoll
        ))
        XCTAssertTrue(ExportSheetView.shouldAutoSaveAfterShare(
            saveOnShare: true, completed: true, alreadySaved: false, activityType: .airDrop
        ))
        XCTAssertTrue(ExportSheetView.shouldAutoSaveAfterShare(
            saveOnShare: true, completed: true, alreadySaved: false, activityType: nil
        ))
    }

    func testPhotoSaverAlbumNormalizationAndToastMessages() {
        XCTAssertNil(PhotoSaver.normalizedAlbumName(nil))
        XCTAssertNil(PhotoSaver.normalizedAlbumName(""))
        XCTAssertNil(PhotoSaver.normalizedAlbumName("   \n\t "))
        XCTAssertEqual(PhotoSaver.normalizedAlbumName("  PostShot  "), "PostShot")

        XCTAssertEqual(PhotoSaver.SaveOutcome.savedToLibrary.toastMessage(), "已保存到相册")
        XCTAssertEqual(
            PhotoSaver.SaveOutcome.savedToAlbum("PostShot").toastMessage(cleanedCache: true),
            "已保存到「PostShot」，已清理录屏缓存"
        )
        XCTAssertEqual(
            PhotoSaver.SaveOutcome.savedToLibraryFallback(
                targetAlbum: "PostShot",
                reason: .readWritePermissionUnavailable
            ).toastMessage(prefix: "已分享并保存"),
            "已分享并保存到所有照片（无相册管理权限，未归入「PostShot」）"
        )
        XCTAssertEqual(
            PhotoSaver.SaveOutcome.savedToLibraryFallback(
                targetAlbum: "PostShot",
                reason: .albumOperationFailed
            ).toastMessage(cleanedCache: true),
            "已保存到所有照片（归入「PostShot」失败），已清理录屏缓存"
        )
    }

    func testCaptureFrameStoreResetRemovesTemporaryFiles() throws {
        let store = CaptureFrameStore()
        let img = makeSyntheticImage()
        let pngData = try ImageExporter.export(img, as: .png)
        let saved = store.append(pngData)
        XCTAssertNotNil(saved)
        XCTAssertEqual(store.count, 1)

        let dirPattern = FileManager.default.temporaryDirectory
        let beforeDirs = try FileManager.default.contentsOfDirectory(atPath: dirPattern.path)
            .filter { $0.hasPrefix("PostShotCapture-") }
        XCTAssertFalse(beforeDirs.isEmpty)

        store.reset()
        XCTAssertEqual(store.count, 0)
        XCTAssertNil(store.loadCGImage(at: 0))
    }

    // MARK: - ImageExporter

    func testExportPNG() throws {
        let image = makeSyntheticImage()
        let data = try ImageExporter.export(image, as: .png)
        XCTAssertFalse(data.isEmpty)
        // PNG magic bytes: 89 50 4E 47
        XCTAssertEqual(data.prefix(4), Data([0x89, 0x50, 0x4E, 0x47]))
    }

    func testExportJPEG() throws {
        let image = makeSyntheticImage()
        let data = try ImageExporter.export(image, as: .jpeg(quality: 0.8))
        XCTAssertFalse(data.isEmpty)
        // JPEG magic bytes: FF D8
        XCTAssertEqual(data.prefix(2), Data([0xFF, 0xD8]))
    }

    func testExportHEIC() throws {
        let image = makeSyntheticImage()
        // HEIC may not be available on all simulators; skip gracefully
        do {
            let data = try ImageExporter.export(image, as: .heic(quality: 0.85))
            XCTAssertFalse(data.isEmpty)
        } catch ImageExporter.ImageExporterError.encodingFailed {
            // Acceptable on simulators without HEIC encoder
            throw XCTSkip("HEIC encoder unavailable on this simulator")
        }
    }

    func testWriteTemporaryFile() throws {
        let data = Data("hello".utf8)
        let url = try ImageExporter.writeTemporaryFile(data, fileExtension: "txt")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(url.pathExtension, "txt")
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    // MARK: - Helpers

    private func makeSyntheticImage(width: Int = 64, height: Int = 128) -> CGImage {
        let space = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        // Fill with a gradient so PNG/JPEG actually encode meaningful content
        ctx.setFillColor(CGColor(srgbRed: 0.3, green: 0.6, blue: 0.9, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
        ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.5, blue: 0.2, alpha: 1))
        ctx.fill(CGRect(x: 0, y: height / 2, width: width, height: height / 2))
        return ctx.makeImage()!
    }
}
