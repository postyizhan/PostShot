// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation
import OSLog
import Vision

/// Sensitive entity categories supported by on-device Vision auto-redaction.
enum AutoRedactCategory: String, CaseIterable, Hashable, Identifiable, Sendable {
    case avatar = "头像"
    case nickname = "昵称"
    case phone = "手机号"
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

/// Zero-dependency Apple Vision detector for avatars, nicknames, mobile numbers, and currency amounts.
enum AutoRedactDetector {

    private static let logger = Logger(subsystem: "com.postshot.app", category: "AutoRedactDetector")
    private static let phoneRegex = try? NSRegularExpression(
        pattern: #"(?<!\d)1[3-9]\d(?:[ -]?\d{4}){2}(?!\d)|(?<!\d)1[3-9]\d[ -]?\*{4}[ -]?\d{4}(?!\d)"#
    )
    private static let amountRegex = try? NSRegularExpression(
        pattern: #"[¥￥$€]\s*\d[\d,]*(?:\.\d{1,2})?|(?<![\d.])\d[\d,]*(?:\.\d{1,2})?\s*(?:元|美元|港币)"#
    )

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

    /// Classifies sensitive text snippets into `.phone`, `.amount`, or `nil`.
    static func classifySensitiveText(_ text: String) -> AutoRedactCategory? {
        classifySensitiveMatch(in: text)?.category
    }

    /// Returns whether a short OCR label sits beside an avatar (or in a top chat title band) as a nickname.
    static func isAvatarAdjacentNickname(
        textRect: CGRect,
        avatarRects: [CGRect],
        text: String
    ) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...18).contains(trimmed.count),
              trimmed.unicodeScalars.contains(where: CharacterSet.letters.contains),
              classifySensitiveText(trimmed) == nil else {
            return false
        }
        if avatarRects.contains(where: { isText($0, adjacentToText: textRect) }) {
            return true
        }
        return !avatarRects.isEmpty && isTopChatTitleBand(textRect, text: trimmed)
    }

    /// Detects avatars, nicknames, phone numbers, and amounts asynchronously off the main thread.
    static func detectRegions(in cgImage: CGImage) async -> [AutoRedactRegion] {
        await detectRegionsAsync(in: cgImage)
    }
}

// MARK: - Private Detection & Tiling Helpers

private extension AutoRedactDetector {

    struct SensitiveMatch {
        let category: AutoRedactCategory
        let range: Range<String.Index>
        let substring: String
    }

    struct OCREntry {
        let text: String
        let rect: CGRect
        let candidate: RecognizedText?
        let bandY: Int
        let bandHeight: Int
    }

    static func classifySensitiveMatch(in text: String) -> SensitiveMatch? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        if let match = phoneRegex?.firstMatch(in: trimmed, range: fullRange),
           let swiftRange = Range(match.range, in: trimmed) {
            return SensitiveMatch(category: .phone, range: swiftRange, substring: String(trimmed[swiftRange]))
        }
        if let match = amountRegex?.firstMatch(in: trimmed, range: fullRange),
           let swiftRange = Range(match.range, in: trimmed) {
            return SensitiveMatch(category: .amount, range: swiftRange, substring: String(trimmed[swiftRange]))
        }
        return nil
    }

    static func isText(_ avatar: CGRect, adjacentToText textRect: CGRect) -> Bool {
        let minAllowedX = avatar.maxX - avatar.width * 0.2
        let maxAllowedX = avatar.maxX + max(0.12, avatar.width * 2.0)
        guard textRect.minX >= minAllowedX, textRect.minX <= maxAllowedX else { return false }
        let verticalTolerance = max(avatar.height * 0.75, textRect.height * 1.4)
        let sameBand = abs(textRect.midY - avatar.midY) <= verticalTolerance
        let reasonableHeight = textRect.height <= max(avatar.height * 1.15, 0.08)
        return sameBand && reasonableHeight
    }

    static func isTopChatTitleBand(_ textRect: CGRect, text: String) -> Bool {
        guard text.count >= 2,
              textRect.midY >= 0.045, textRect.midY <= 0.105,
              textRect.midX >= 0.34, textRect.midX <= 0.66,
              textRect.width <= 0.42, textRect.height <= 0.05 else {
            return false
        }
        return true
    }

    static func detectRegionsAsync(in cgImage: CGImage) async -> [AutoRedactRegion] {
        let width = cgImage.width, height = cgImage.height
        guard width > 0, height > 0 else { return [] }
        let bands = verticalBands(width: width, height: height)

        var avatarRegions: [AutoRedactRegion] = []
        var textEntries: [OCREntry] = []

        for band in bands {
            guard !Task.isCancelled else { return [] }
            guard let chunk = band.height == height
                ? cgImage
                : cgImage.cropping(to: CGRect(x: 0, y: band.y, width: width, height: band.height)) else {
                continue
            }
            let result = await scanBand(chunk, bandY: band.y, bandHeight: band.height, totalHeight: height)
            avatarRegions.append(contentsOf: result.avatars)
            textEntries.append(contentsOf: result.texts)
        }

        guard !Task.isCancelled else { return [] }
        let uniqueAvatars = deduplicate(avatarRegions)
        let avatarRects = uniqueAvatars.map(\.normalizedRect)
        let sensitiveTexts = classifyEntries(textEntries, avatarRects: avatarRects, totalHeight: height)
        return uniqueAvatars + deduplicate(sensitiveTexts)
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
    ) async -> (avatars: [AutoRedactRegion], texts: [OCREntry]) {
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

        let avatars: [AutoRedactRegion] = faces.compactMap { obs in
            let local = topDownNormalizedRect(fromVisionRect: obs.boundingBox.cgRect)
            let expanded = expandAvatarRect(local)
            let global = mapToGlobal(expanded, bandY: bandY, bandHeight: bandHeight, totalHeight: totalHeight)
            guard global.width > 0.005, global.height > 0.005 else { return nil }
            return AutoRedactRegion(category: .avatar, normalizedRect: global)
        }

        let texts: [OCREntry] = recognizedTexts.compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let local = topDownNormalizedRect(fromVisionRect: obs.boundingBox.cgRect)
            let global = mapToGlobal(local, bandY: bandY, bandHeight: bandHeight, totalHeight: totalHeight)
            return OCREntry(text: top.string, rect: global, candidate: top, bandY: bandY, bandHeight: bandHeight)
        }
        return (avatars, texts)
    }

    static func perform<R: ImageProcessingRequest, T>(
        _ request: R,
        on image: CGImage,
        label: String,
        bandY: Int
    ) async -> [T] where R.Result == [T] {
        do {
            return try await request.perform(on: image)
        } catch is CancellationError {
            return []
        } catch {
            if !Task.isCancelled {
                logger.error("\(label, privacy: .public) failed at band y=\(bandY): \(error.localizedDescription, privacy: .public)")
            }
            return []
        }
    }

    static func classifyEntries(
        _ entries: [OCREntry],
        avatarRects: [CGRect],
        totalHeight: Int
    ) -> [AutoRedactRegion] {
        var results: [AutoRedactRegion] = []
        for entry in entries {
            if let match = classifySensitiveMatch(in: entry.text) {
                let rect = matchedSubRect(for: entry, match: match, totalHeight: totalHeight)
                results.append(AutoRedactRegion(category: match.category, normalizedRect: rect, matchedText: match.substring))
            } else if isAvatarAdjacentNickname(textRect: entry.rect, avatarRects: avatarRects, text: entry.text) {
                let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
                results.append(AutoRedactRegion(category: .nickname, normalizedRect: entry.rect, matchedText: trimmed))
            }
        }
        return results
    }

    static func matchedSubRect(for entry: OCREntry, match: SensitiveMatch, totalHeight: Int) -> CGRect {
        let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let candidate = entry.candidate,
              match.substring.count < trimmed.count,
              let fullRange = entry.text.range(of: match.substring),
              let box = candidate.boundingBox(for: fullRange) else {
            return entry.rect
        }
        let local = topDownNormalizedRect(fromVisionRect: box.boundingBox.cgRect)
        return mapToGlobal(local, bandY: entry.bandY, bandHeight: entry.bandHeight, totalHeight: totalHeight)
    }

    static func expandAvatarRect(_ rect: CGRect) -> CGRect {
        let expanded = rect.insetBy(dx: -rect.width * 0.25, dy: -rect.height * 0.25)
        let minX = min(1, max(0, expanded.minX))
        let minY = min(1, max(0, expanded.minY))
        let maxX = min(1, max(minX, expanded.maxX))
        let maxY = min(1, max(minY, expanded.maxY))
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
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
            if let existingIdx = kept.firstIndex(where: {
                $0.category == region.category && isOverlapping($0.normalizedRect, region.normalizedRect)
            }) {
                let existingArea = kept[existingIdx].normalizedRect.width * kept[existingIdx].normalizedRect.height
                let candidateArea = region.normalizedRect.width * region.normalizedRect.height
                if candidateArea > existingArea { kept[existingIdx] = region }
            } else {
                kept.append(region)
            }
        }
        return kept
    }

    static func isOverlapping(_ a: CGRect, _ b: CGRect) -> Bool {
        let inter = a.intersection(b)
        guard !inter.isNull, !inter.isEmpty else { return false }
        let interArea = inter.width * inter.height
        let minArea = min(a.width * a.height, b.width * b.height)
        return minArea > 0 && (interArea / minArea) >= 0.45
    }
}
