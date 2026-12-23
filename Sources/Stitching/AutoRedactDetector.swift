// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation
import NaturalLanguage
import OSLog
import Vision

/// High-confidence sensitive entity categories supported by on-device auto-redaction.
enum AutoRedactCategory: String, CaseIterable, Hashable, Identifiable, Sendable {
    case avatar = "头像"
    case face = "人脸"
    case name = "姓名"
    case nickname = "昵称"
    case phone = "手机号"
    case email = "邮箱"
    case idCard = "身份证号"
    case bankCard = "银行卡号"
    case amount = "金额"

    var id: String { rawValue }
    var title: String { rawValue }
}

/// Detected or user-toggled sensitive region in normalized top-down (`0...1`) image coordinates.
struct AutoRedactRegion: Identifiable, Equatable, Hashable, Sendable {
    let id: UUID
    let category: AutoRedactCategory
    let normalizedRect: CGRect
    var isEnabled: Bool
    let matchedText: String

    init(
        id: UUID = UUID(),
        category: AutoRedactCategory,
        normalizedRect: CGRect,
        isEnabled: Bool = true,
        matchedText: String = ""
    ) {
        self.id = id
        self.category = category
        self.normalizedRect = normalizedRect
        self.isEnabled = isEnabled
        self.matchedText = matchedText
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(category)
        hasher.combine(normalizedRect.origin.x)
        hasher.combine(normalizedRect.origin.y)
        hasher.combine(normalizedRect.size.width)
        hasher.combine(normalizedRect.size.height)
        hasher.combine(isEnabled)
        hasher.combine(matchedText)
    }
}

/// Result of an auto-redaction scan pass, reporting any band failures for user warning.
struct AutoRedactScanResult: Sendable {
    let regions: [AutoRedactRegion]
    let failedBandCount: Int
}

/// Zero-dependency on-device detector for chat avatars, human faces, nicknames, and sensitive text entities.
enum AutoRedactDetector {

    private static let logger = Logger(subsystem: "com.postshot.app", category: "AutoRedactDetector")

    /// Converts Vision bottom-left normalized rect to top-down `[0, 1]` coordinates.
    static func topDownNormalizedRect(fromVisionRect rect: CGRect) -> CGRect {
        let minX = min(1, max(0, rect.origin.x))
        let maxX = min(1, max(minX, rect.origin.x + rect.width))
        let flippedMinY = 1.0 - rect.origin.y - rect.height
        let flippedMaxY = 1.0 - rect.origin.y
        let minY = min(1, max(0, flippedMinY))
        let maxY = min(1, max(minY, flippedMaxY))
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Classifies the highest-priority sensitive entity in `text`, or `nil` if none matches.
    static func classifySensitiveText(_ text: String) -> AutoRedactCategory? {
        AutoRedactTextClassifier.classifySensitiveText(text)
    }

    /// Returns whether a short OCR label sits beside a left/right chat avatar as a nickname.
    static func isAvatarAdjacentNickname(
        textRect: CGRect,
        avatarRects: [CGRect],
        text: String
    ) -> Bool {
        AutoRedactTextClassifier.isAvatarAdjacentNickname(textRect: textRect, avatarRects: avatarRects, text: text)
    }

    /// Drops any `.face` region covered by a detected `.avatar` so photo avatars are never double-boxed.
    static func filterFacesCoveredByAvatars(
        faces: [AutoRedactRegion],
        avatars: [AutoRedactRegion]
    ) -> [AutoRedactRegion] {
        guard !avatars.isEmpty else { return faces }
        return faces.filter { face in
            let fRect = face.normalizedRect
            let center = CGPoint(x: fRect.midX, y: fRect.midY)
            let fArea = fRect.width * fRect.height
            return !avatars.contains { avatar in
                let aRect = avatar.normalizedRect
                if aRect.contains(center) { return true }
                let inter = fRect.intersection(aRect)
                guard !inter.isNull, !inter.isEmpty, fArea > 0 else { return false }
                return (inter.width * inter.height) / fArea >= 0.35
            }
        }
    }

    /// Detects chat avatars, human faces, nicknames, and sensitive entities, reporting band failures.
    static func scan(in cgImage: CGImage) async -> AutoRedactScanResult {
        await scanAsync(in: cgImage)
    }

    /// Detects chat avatars, human faces, nicknames, phones, emails, ID cards, bank cards, and amounts.
    static func detectRegions(in cgImage: CGImage) async -> [AutoRedactRegion] {
        await scan(in: cgImage).regions
    }
}

// MARK: - Private Detection & Tiling Helpers

private extension AutoRedactDetector {

    nonisolated static func detectAvatarsAsync(in cgImage: CGImage) async -> [CGRect] {
        guard !Task.isCancelled else { return [] }
        return ChatAvatarDetector.detectAvatars(in: cgImage)
    }

    static func scanAsync(in cgImage: CGImage) async -> AutoRedactScanResult {
        let width = cgImage.width, height = cgImage.height
        guard width > 0, height > 0 else { return AutoRedactScanResult(regions: [], failedBandCount: 0) }

        async let avatarRectsTask: [CGRect] = detectAvatarsAsync(in: cgImage)
        let bands = verticalBands(width: width, height: height)
        var faceRegions: [AutoRedactRegion] = []
        var textEntries: [RedactOCREntry] = []
        var failedBandCount = 0

        for band in bands {
            guard !Task.isCancelled else { return AutoRedactScanResult(regions: [], failedBandCount: 0) }
            guard let chunk = band.height == height
                ? cgImage
                : cgImage.cropping(to: CGRect(x: 0, y: band.y, width: width, height: band.height)) else {
                failedBandCount += 1
                continue
            }
            let result = await scanBand(chunk, bandY: band.y, bandHeight: band.height, totalHeight: height)
            if result.failed { failedBandCount += 1 }
            faceRegions.append(contentsOf: result.faces)
            textEntries.append(contentsOf: result.texts)
        }

        let detectedAvatarRects = await avatarRectsTask
        guard !Task.isCancelled else { return AutoRedactScanResult(regions: [], failedBandCount: 0) }

        let avatars = deduplicate(detectedAvatarRects.map {
            AutoRedactRegion(category: .avatar, normalizedRect: $0)
        })
        let uniqueFaces = filterFacesCoveredByAvatars(faces: deduplicate(faceRegions), avatars: avatars)
        let textRegions = extractTextRegions(
            entries: textEntries,
            avatarRects: avatars.map(\.normalizedRect),
            imageWidth: width,
            imageHeight: height
        )
        return AutoRedactScanResult(
            regions: avatars + uniqueFaces + deduplicate(textRegions),
            failedBandCount: failedBandCount
        )
    }

    static func verticalBands(width: Int, height: Int) -> [(y: Int, height: Int)] {
        guard CGFloat(height) > CGFloat(width) * 2.5 else { return [(0, height)] }
        let chunkHeight = max(64, Int((CGFloat(width) * 1.8).rounded()))
        let overlap = max(24, Int((CGFloat(chunkHeight) * 0.2).rounded()))
        let step = max(1, chunkHeight - overlap)
        var bands: [(Int, Int)] = []
        var y = 0
        while y < height {
            let h = min(chunkHeight, height - y)
            bands.append((y, h))
            if y + h >= height { break }
            y += step
        }
        return bands
    }

    static func scanBand(
        _ image: CGImage,
        bandY: Int,
        bandHeight: Int,
        totalHeight: Int
    ) async -> (faces: [AutoRedactRegion], texts: [RedactOCREntry], failed: Bool) {
        let faceRequest = DetectFaceRectanglesRequest()
        var textRequest = RecognizeTextRequest()
        textRequest.recognitionLanguages = [
            Locale.Language(identifier: "zh-Hans"),
            Locale.Language(identifier: "en-US")
        ]
        textRequest.recognitionLevel = .accurate
        textRequest.usesLanguageCorrection = false
        let configuredTextRequest = textRequest

        async let faceResults = perform(faceRequest, on: image, label: "Face detection", bandY: bandY)
        async let textResults = perform(configuredTextRequest, on: image, label: "Text recognition", bandY: bandY)
        let (faces, recognizedTexts) = await (faceResults, textResults)

        let faceRegions: [AutoRedactRegion] = faces.items.compactMap { obs in
            let local = topDownNormalizedRect(fromVisionRect: obs.boundingBox.cgRect)
            let expanded = expandFaceRect(local)
            let global = mapToGlobal(expanded, bandY: bandY, bandHeight: bandHeight, totalHeight: totalHeight)
            guard global.width > 0.005, global.height > 0.005 else { return nil }
            return AutoRedactRegion(category: .face, normalizedRect: global)
        }

        let texts: [RedactOCREntry] = recognizedTexts.items.compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let local = topDownNormalizedRect(fromVisionRect: obs.boundingBox.cgRect)
            let global = mapToGlobal(local, bandY: bandY, bandHeight: bandHeight, totalHeight: totalHeight)
            return RedactOCREntry(text: top.string, rect: global, candidate: top, bandY: bandY, bandHeight: bandHeight)
        }
        return (faceRegions, texts, faces.failed || recognizedTexts.failed)
    }

    static func perform<R: ImageProcessingRequest, T>(
        _ request: R,
        on image: CGImage,
        label: String,
        bandY: Int
    ) async -> (items: [T], failed: Bool) where R.Result == [T] {
        do {
            return (try await request.perform(on: image), false)
        } catch is CancellationError {
            return ([], false)
        } catch {
            if !Task.isCancelled {
                logger.error("\(label, privacy: .public) failed at band y=\(bandY): \(error.localizedDescription, privacy: .public)")
            }
            return ([], !Task.isCancelled)
        }
    }

    static func extractTextRegions(
        entries: [RedactOCREntry],
        avatarRects: [CGRect],
        imageWidth: Int,
        imageHeight: Int
    ) -> [AutoRedactRegion] {
        var results: [AutoRedactRegion] = []
        let nameTagger = NLTagger(tagSchemes: [.nameType])
        let resolve: (RedactOCREntry, Range<String.Index>) -> CGRect = { entry, range in
            subRect(for: entry, range: range, totalHeight: imageHeight)
        }
        for entry in entries {
            let matches = AutoRedactTextClassifier.classifySensitiveMatches(in: entry.text, nameTagger: nameTagger)
            for match in matches {
                let rect = padTextRect(resolve(entry, match.range))
                results.append(AutoRedactRegion(category: match.category, normalizedRect: rect, matchedText: match.substring))
            }
        }
        let nicknames = AutoRedactTextClassifier.detectNicknameRegions(
            from: entries,
            avatarRects: avatarRects,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            nameTagger: nameTagger,
            resolveSubRect: resolve
        ).map { region in
            AutoRedactRegion(
                id: region.id,
                category: region.category,
                normalizedRect: padTextRect(region.normalizedRect),
                isEnabled: region.isEnabled,
                matchedText: region.matchedText
            )
        }
        results.append(contentsOf: nicknames)
        return results
    }

    static func subRect(for entry: RedactOCREntry, range: Range<String.Index>, totalHeight: Int) -> CGRect {
        let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let candidate = entry.candidate,
              entry.text[range].count < trimmed.count,
              let box = candidate.boundingBox(for: range) else {
            return entry.rect
        }
        let local = topDownNormalizedRect(fromVisionRect: box.boundingBox.cgRect)
        return mapToGlobal(local, bandY: entry.bandY, bandHeight: entry.bandHeight, totalHeight: totalHeight)
    }

    static func clampUnitRect(_ rect: CGRect) -> CGRect {
        let minX = min(1, max(0, rect.minX))
        let minY = min(1, max(0, rect.minY))
        let maxX = min(1, max(minX, rect.maxX))
        let maxY = min(1, max(minY, rect.maxY))
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    static func padTextRect(_ rect: CGRect) -> CGRect {
        let padded = rect.insetBy(dx: -rect.height * 0.12, dy: -rect.height * 0.08)
        return clampUnitRect(padded)
    }

    static func expandFaceRect(_ rect: CGRect) -> CGRect {
        let expanded = rect.insetBy(dx: -rect.width * 0.25, dy: -rect.height * 0.25)
        return clampUnitRect(expanded)
    }

    static func mapToGlobal(_ rect: CGRect, bandY: Int, bandHeight: Int, totalHeight: Int) -> CGRect {
        guard totalHeight > 0 else { return rect }
        let ratio = CGFloat(bandHeight) / CGFloat(totalHeight)
        let yOffset = CGFloat(bandY) / CGFloat(totalHeight)
        return CGRect(
            x: rect.minX,
            y: min(1, max(0, yOffset + rect.minY * ratio)),
            width: rect.width,
            height: min(1, rect.height * ratio)
        )
    }

    static func deduplicate(_ regions: [AutoRedactRegion]) -> [AutoRedactRegion] {
        var kept: [AutoRedactRegion] = []
        for region in regions {
            guard let existingIdx = kept.firstIndex(where: {
                $0.category == region.category && isOverlapping($0.normalizedRect, region.normalizedRect)
            }) else {
                kept.append(region)
                continue
            }
            kept[existingIdx] = mergeOrSelect(existing: kept[existingIdx], candidate: region)
        }
        return kept
    }

    static func mergeOrSelect(existing: AutoRedactRegion, candidate: AutoRedactRegion) -> AutoRedactRegion {
        if iou(existing.normalizedRect, candidate.normalizedRect) >= 0.45 {
            let mergedRect = clampUnitRect(existing.normalizedRect.union(candidate.normalizedRect))
            let mergedText = candidate.matchedText.count > existing.matchedText.count
                ? candidate.matchedText
                : existing.matchedText
            return AutoRedactRegion(
                id: existing.id,
                category: existing.category,
                normalizedRect: mergedRect,
                isEnabled: existing.isEnabled || candidate.isEnabled,
                matchedText: mergedText
            )
        }
        let existingArea = existing.normalizedRect.width * existing.normalizedRect.height
        let candidateArea = candidate.normalizedRect.width * candidate.normalizedRect.height
        return candidateArea > existingArea ? candidate : existing
    }

    static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        guard !inter.isNull, !inter.isEmpty else { return 0 }
        let interArea = inter.width * inter.height
        let unionArea = (a.width * a.height) + (b.width * b.height) - interArea
        return unionArea > 0 ? interArea / unionArea : 0
    }

    static func isOverlapping(_ a: CGRect, _ b: CGRect) -> Bool {
        let inter = a.intersection(b)
        guard !inter.isNull, !inter.isEmpty else { return false }
        let interArea = inter.width * inter.height
        let minArea = min(a.width * a.height, b.width * b.height)
        return minArea > 0 && (interArea / minArea) >= 0.45
    }
}
