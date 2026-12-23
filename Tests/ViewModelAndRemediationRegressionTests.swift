// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI
import Testing
@testable import PostShot

@MainActor
@Suite struct ViewModelAndRemediationRegressionTests {
    private func image(_ id: String) -> SelectedImage {
        let cg = SyntheticImageFixtures.makeSolidRGBAImage(width: 64, height: 128)
        return SelectedImage(cgImage: cg, thumbnail: UIImage(cgImage: cg), assetIdentifier: id)
    }

    private var region: AutoRedactRegion {
        AutoRedactRegion(category: .phone, normalizedRect: CGRect(x: 0.25, y: 0.125, width: 0.5, height: 0.25),
                         isEnabled: false, matchedText: "138****1234")
    }

    @Test func headerAndFooterModesRespectAlignmentAndManualCrop() {
        let model = StitchViewModel()
        model.alignmentTopCrop = 0.14
        model.topCropFraction = 0.10
        model.bottomCropFraction = 0.13
        #expect(model.effectiveOutputTopCrop == 0.10)
        #expect(model.effectiveOutputBottomCrop == 0.13)
        model.headerMode = .navBarOnly
        #expect(model.effectiveOutputTopCrop == FixedBarDetector.recordingStatusBandFloor)
        model.alignmentTopCrop = 0.01
        #expect(model.effectiveOutputTopCrop == 0.01)
        model.headerMode = .full
        model.keepFooter = true
        #expect(model.effectiveOutputTopCrop == 0)
        #expect(model.effectiveOutputBottomCrop == 0)
    }

    @Test func newSelectionResetsEditsAndSnapshotRestoresOriginalInputs() {
        let model = StitchViewModel()
        let first = image("first")
        model.load(decodedImages: [first])
        model.result = StitchResult(image: first.cgImage, sourceAssetIdentifiers: ["first"])
        model.headerMode = .full
        model.keepFooter = true
        model.topCropFraction = 0.15
        model.alignmentBottomCrop = 0.08
        model.lastComposedTopPixels = 16
        model.markup.autoRedactRegions = [region]
        model.notePreExcluded(indices: [0, 2])
        let snapshot = model.makeEditSnapshot()
        model.load(decodedImages: [image("second")])
        #expect(model.markup == EditorMarkupState())
        #expect(model.result == nil && model.stitchNotice == nil)
        #expect(model.headerMode == .none && !model.keepFooter)
        #expect(model.topCropFraction == 0 && model.alignmentBottomCrop == 0)
        #expect(model.lastComposedTopPixels == 0)
        model.present(error: "stale error")
        model.restoreEditSnapshot(snapshot)
        #expect(model.images == [first])
        #expect(model.result?.id == snapshot.result?.id)
        #expect(model.headerMode == .full && model.keepFooter)
        #expect(model.topCropFraction == 0.15 && model.alignmentBottomCrop == 0.08)
        #expect(model.lastComposedTopPixels == 16)
        #expect(model.stitchNotice?.contains("1、3") == true)
        #expect(model.errorMessage == nil && !model.isShowingError)
    }

    @Test func recropCannotSupersedeStructuralStitch() {
        let model = StitchViewModel()
        model.load(decodedImages: [image("a"), image("b")])
        model.stitch()
        let generation = model.stitchGeneration
        #expect(model.isFullStitchInFlight)
        model.recompositeOutput()
        #expect(model.stitchGeneration == generation)
        #expect(model.isFullStitchInFlight && model.isStitching)
        let flag = model.activeCancelFlag
        model.load(decodedImages: [image("replacement")])
        #expect(flag?.withLock { $0 } == true)
        #expect(model.stitchGeneration != generation)
        #expect(!model.isFullStitchInFlight && !model.isStitching)
    }

    @Test func cleanupUsesOnlyContributingAssetsInResolvedOrder() {
        let model = StitchViewModel()
        let inputs = [image("skipped"), image("b"), image("a")]
        model.load(decodedImages: inputs)
        let spans = [0, 1, nil, 1].enumerated().map { i, index in
            SegmentSpan(id: i, sourceIndex: index, topFraction: CGFloat(i) / 4, bottomFraction: CGFloat(i + 1) / 4)
        }
        let report = StitchReport(image: inputs[2].cgImage, skippedIndices: [2], backfilledCount: 1,
                                  segmentSpans: spans, orderAdjustment: .reversed, resolvedOrder: [2, 1, 0])
        model.handleStitchOutcome(.success(report), appliedOutputTop: 0)
        #expect(Set(model.result?.sourceAssetIdentifiers ?? []) == ["a", "b"])
        #expect(model.result?.sourceAssetIdentifiers.count == 2)
        #expect(model.images.first?.assetIdentifier == "a")
        #expect(model.stitchNotice?.contains("反向滚动") == true)
        #expect(model.stitchNotice?.contains("第 3 张") == true)
        #expect(model.stitchNotice?.contains("补齐 1 帧") == true)
        let previous = model.result?.id
        model.handleStitchOutcome(.failure(.cancelled), appliedOutputTop: 0)
        #expect(model.result?.id == previous && !model.isShowingError)
        #expect(model.describe(.cancelled) == "已取消拼接。")
        #expect(model.failedLoadMessage(prefix: "截图", indices: [0, 2]).contains("1、3"))
    }

    @Test func sameSecondScreenshotsKeepChronologyAndSessionIdentity() {
        let date = Date(timeIntervalSinceReferenceDate: 10_000)
        let newestFirst = ["c", "b", "a"].map {
            ScreenshotGrouping.ScreenshotMeta(id: $0, creationDate: date, pixelWidth: 200, pixelHeight: 400)
        }
        let sessions = ScreenshotGrouping.group(newestFirst)
        #expect(sessions.first?.items.map(\.id) == ["a", "b", "c"])
        #expect(sessions.first?.id == "a")
        #expect(ScreenshotGrouping.group(newestFirst).first?.id == sessions.first?.id)
    }

    @Test func daySectionsUseLocalCalendarAndOmitEmptySections() throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let sessions = try [-4, -1, 0].map { offset in
            let date = try #require(calendar.date(byAdding: .day, value: offset, to: today))
            let item = ScreenshotGrouping.ScreenshotMeta(id: String(offset), creationDate: date,
                                                         pixelWidth: 200, pixelHeight: 400)
            return ScreenshotGrouping.ScreenshotSession(items: [item])
        }
        let groups = SessionDaySection.grouped(from: sessions)
        #expect(groups.map(\.id) == ["today", "yesterday", "earlier"])
        #expect(groups.flatMap(\.sessions).map(\.id) == ["0", "-1", "-4"])
        #expect(SessionDaySection.grouped(from: [sessions[0]]).map(\.id) == ["earlier"])
        #expect(SessionDaySection.grouped(from: []).isEmpty)
    }

    @Test func cropRemapsStrokesStickersAndClippedPrivacyRegionsTogether() {
        var markup = EditorMarkupState()
        let point = CGPoint(x: 0.5, y: 0.375)
        markup.appendStroke(MarkupStroke(points: [point], color: .red, lineWidthFraction: 0.01, opacity: 1))
        markup.addSticker(text: "keep", normalizedCenter: point)
        markup.addSticker(text: "remove", normalizedCenter: CGPoint(x: 0.5, y: 0.1))
        let original = region
        markup.autoRedactRegions = [original]
        markup.remapVertically(oldHeight: 800, newHeight: 400, deltaTopPixels: -200)
        #expect(markup.strokes.first?.points == [CGPoint(x: 0.5, y: 0.25)])
        #expect(markup.stickers.map(\.text) == ["keep"])
        #expect(markup.stickers.first?.position.y == 0.25)
        let clipped = markup.autoRedactRegions.first
        #expect(clipped?.normalizedRect == CGRect(x: 0.25, y: 0, width: 0.5, height: 0.25))
        #expect(clipped?.id == original.id && clipped?.isEnabled == false)
        let before = markup
        markup.remapVertically(oldHeight: 400, newHeight: 0, deltaTopPixels: 10)
        #expect(markup == before)
    }

    @Test func replacementPreservesUndoAndRedoBranches() {
        #expect(EditorBeautifyPreferences.defaultPreset == .original)
        #expect(BeautifyPresetMode.matching(.defaultPreset) == .original)
        let crop = EditorCropState(topCropFraction: 0, bottomCropFraction: 0, headerMode: .none, keepFooter: false)
        let base = EditorStateSnapshot(crop: crop, markup: EditorMarkupState())
        var updated = base
        updated.crop.topCropFraction = 0.1
        var final = updated
        final.crop.keepFooter = true
        var history = EditorUndoStack()
        history.reset(to: base)
        history.record(updated)
        history.record(final)
        _ = history.undo()
        updated.markup.autoRedactRegions = [region]
        history.replaceCurrent(with: updated)
        let first = history.undo()
        let second = history.redo()
        let third = history.redo()
        #expect(first == base && second == updated && third == final)
        #expect(!history.canRedo)
    }

    @Test func existingRedactionsSkipScanAndResetCancelsPendingWork() {
        let controller = EditorRedactController()
        let result = StitchResult(image: image("a").cgImage, sourceAssetIdentifiers: [])
        for force in [false, true] {
            controller.triggerAutoScan(for: result, existingRegions: [region], force: force,
                                       currentTargets: { [.phone] }, applyRegions: { _ in Issue.record("Stale scan") })
            #expect(controller.isScanningRedact == force)
        }
        controller.resetForNewResult()
        #expect(!controller.isScanningRedact && controller.lastScanWarning == nil)
        #expect(controller.blurPreviewImage == nil && controller.mosaicPreviewImage == nil)
    }
}
