// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation
import NaturalLanguage
import Vision

/// Non-overlapping sensitive substring match extracted from an OCR line.
struct SensitiveTextMatch: Equatable, Sendable {
    let category: AutoRedactCategory
    let range: Range<String.Index>
    let substring: String
}

/// OCR line entry mapped into top-down global `[0, 1]` coordinates with optional sub-range lookup.
struct RedactOCREntry {
    let text: String
    let rect: CGRect
    let candidate: RecognizedText?
    let bandY: Int
    let bandHeight: Int
}

/// Lightweight layout context derived from detected chat avatar columns.
struct ChatLayoutContext: Equatable, Sendable {
    let leftAvatarCount: Int
    let rightAvatarCount: Int
    var hasChatAvatars: Bool { leftAvatarCount + rightAvatarCount > 0 }

    static func from(avatarRects: [CGRect]) -> ChatLayoutContext {
        let left = avatarRects.filter { $0.midX < 0.35 }.count
        let right = avatarRects.filter { $0.midX > 0.65 }.count
        return ChatLayoutContext(leftAvatarCount: left, rightAvatarCount: right)
    }
}

/// Pure text classification, role-badge stripping, and context-gated bidirectional nickname rules.
enum AutoRedactTextClassifier {

    /// Returns all non-overlapping high-confidence sensitive matches in priority order.
    static func classifySensitiveMatches(in text: String, nameTagger: NLTagger? = nil) -> [SensitiveTextMatch] {
        guard !text.isEmpty else { return [] }
        var matches: [SensitiveTextMatch] = []
        let r = AutoRedactTextRules.self
        collect(r.emailRegex, category: .email, in: text, into: &matches)
        collect(r.idCardRegex, category: .idCard, in: text, boundary: { r.hasNonAlnumLead(in: text, before: $0.lowerBound) }, validator: r.isValidOrMaskedChineseIDCard, into: &matches)
        collect(r.maskedBankCardRegex, category: .bankCard, in: text, boundary: { r.hasNonDigitLead(in: text, before: $0.lowerBound) }, validator: r.isValidOrMaskedBankCard, into: &matches)
        collect(r.bankCardRegex, category: .bankCard, in: text, boundary: { r.hasNonDigitLead(in: text, before: $0.lowerBound) }, validator: r.isValidBankCard, into: &matches)
        collect(r.phoneRegex, category: .phone, in: text, boundary: { r.hasNonDigitLead(in: text, before: $0.lowerBound) }, into: &matches)
        collect(r.amountRegex, category: .amount, in: text, boundary: { r.hasValidAmountLead(in: text, range: $0) }, into: &matches)
        collect(r.mentionRegex, category: .nickname, in: text, boundary: { r.hasValidMentionLead(in: text, before: $0.lowerBound) }, into: &matches)
        matches.append(contentsOf: PersonalNameDetector.detectNames(in: text, excluding: matches.map(\.range), tagger: nameTagger))
        return matches.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    static func classifySensitiveText(_ text: String, nameTagger: NLTagger? = nil) -> AutoRedactCategory? {
        classifySensitiveMatches(in: text, nameTagger: nameTagger).first?.category
    }

    static func isRoleBadgeOnly(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.wholeMatch(of: AutoRedactTextRules.pureRoleBadgeRegex) != nil
    }

    /// Strips leading QQ/group level badges (e.g. `"LV17 管理员 斑夏"` → `"斑夏"`).
    static func nicknameRangeStrippingRoleBadge(in text: String) -> Range<String.Index>? {
        let trimmedStart = text.firstIndex(where: { !$0.isWhitespace }) ?? text.endIndex
        guard trimmedStart < text.endIndex else { return nil }
        let trimmedEnd = text[trimmedStart...]
            .lastIndex(where: { !$0.isWhitespace })
            .map { text.index(after: $0) } ?? text.endIndex
        let trimmed = String(text[trimmedStart..<trimmedEnd])
        guard !isRoleBadgeOnly(trimmed) else { return nil }

        if let match = trimmed.prefixMatch(of: AutoRedactTextRules.leadingRoleBadgeRegex) {
            let offset = trimmed.distance(from: trimmed.startIndex, to: match.range.upperBound)
            let start = text.index(trimmedStart, offsetBy: offset)
            let strippedStart = text[start..<trimmedEnd].firstIndex(where: { !$0.isWhitespace }) ?? trimmedEnd
            guard strippedStart < trimmedEnd else { return nil }
            let remainder = String(text[strippedStart..<trimmedEnd])
            guard !isRoleBadgeOnly(remainder) else { return nil }
            return strippedStart..<trimmedEnd
        }
        return trimmedStart..<trimmedEnd
    }

    static func isNonNicknameSystemText(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...18).contains(trimmed.count),
              trimmed.unicodeScalars.contains(where: CharacterSet.letters.contains) else {
            return true
        }
        if trimmed.wholeMatch(of: AutoRedactTextRules.timestampRegex) != nil { return true }
        if trimmed.wholeMatch(of: AutoRedactTextRules.statusBarRegex) != nil { return true }
        return false
    }

    /// Checks whether a role-badged inline label sits beside a left or right chat avatar as a nickname.
    static func isAvatarAdjacentNickname(textRect: CGRect, avatarRects: [CGRect], text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let strippedRange = nicknameRangeStrippingRoleBadge(in: trimmed),
              strippedRange.lowerBound > trimmed.startIndex else {
            return false
        }
        let nickname = String(trimmed[strippedRange])
        guard !isNonNicknameSystemText(nickname), classifySensitiveText(nickname) == nil else {
            return false
        }
        return avatarRects.contains { avatar in
            let isLeft = avatar.midX < 0.35
            let isRight = avatar.midX > 0.65
            if isLeft { return isRightOf(avatar: avatar, textRect: textRect) }
            if isRight { return isLeftOf(avatar: avatar, textRect: textRect) }
            return isRightOf(avatar: avatar, textRect: textRect)
        }
    }

    /// Extracts bidirectional speaker nicknames (QQ role badges + WeChat group names) and context-gated top titles.
    static func detectNicknameRegions(
        from entries: [RedactOCREntry],
        avatarRects: [CGRect],
        imageWidth: Int,
        imageHeight: Int,
        nameTagger: NLTagger? = nil,
        resolveSubRect: (RedactOCREntry, Range<String.Index>) -> CGRect
    ) -> [AutoRedactRegion] {
        let context = ChatLayoutContext.from(avatarRects: avatarRects)
        var results: [AutoRedactRegion] = []
        for avatar in avatarRects {
            if let hit = bestSpeakerNickname(for: avatar, in: entries, context: context, nameTagger: nameTagger) {
                let rect = resolveSubRect(hit.entry, hit.range)
                let label = String(hit.entry.text[hit.range])
                results.append(AutoRedactRegion(category: .nickname, normalizedRect: rect, matchedText: label))
            }
        }
        for entry in entries where isTopChatTitleBand(
            entry.rect,
            text: entry.text,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            hasChatAvatars: context.hasChatAvatars,
            nameTagger: nameTagger
        ) {
            if let range = nicknameRangeStrippingRoleBadge(in: entry.text) {
                let rect = resolveSubRect(entry, range)
                let label = String(entry.text[range])
                results.append(AutoRedactRegion(category: .nickname, normalizedRect: rect, matchedText: label))
            }
        }
        return results
    }

    /// Detects centered top navigation-bar chat titles across both `full` and `navBarOnly` header modes.
    static func isTopChatTitleBand(
        _ rect: CGRect,
        text: String,
        imageWidth: Int,
        imageHeight: Int,
        hasChatAvatars: Bool = false,
        nameTagger: NLTagger? = nil
    ) -> Bool {
        guard imageWidth > 0, imageHeight > 0 else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...24).contains(trimmed.count),
              !isRoleBadgeOnly(trimmed),
              !isNonNicknameSystemText(trimmed),
              !AutoRedactTextRules.isNonChatPageTitle(trimmed),
              classifySensitiveText(trimmed, nameTagger: nameTagger) == nil else {
            return false
        }
        if !hasChatAvatars && !AutoRedactTextRules.hasExplicitChatTitleIndicator(trimmed) {
            return false
        }
        let aspect = CGFloat(imageHeight) / CGFloat(imageWidth)
        let yInWidths = rect.midY * aspect
        let hInWidths = rect.height * aspect
        return (0.030...0.275).contains(yInWidths)
            && (0.28...0.72).contains(rect.midX)
            && rect.width <= 0.56
            && hInWidths <= 0.10
    }
}

// MARK: - Private Matching & Geometry

private extension AutoRedactTextClassifier {

    static func collect(
        _ regex: Regex<Substring>,
        category: AutoRedactCategory,
        in text: String,
        boundary: ((Range<String.Index>) -> Bool)? = nil,
        validator: ((String) -> Bool)? = nil,
        into matches: inout [SensitiveTextMatch]
    ) {
        for found in text.matches(of: regex) {
            let range = found.range
            if let boundary, !boundary(range) { continue }
            guard !matches.contains(where: { $0.range.overlaps(range) }) else { continue }
            let sub = String(text[range])
            if let validator, !validator(sub) { continue }
            matches.append(SensitiveTextMatch(category: category, range: range, substring: sub))
        }
    }

    static func bestSpeakerNickname(
        for avatar: CGRect,
        in entries: [RedactOCREntry],
        context: ChatLayoutContext,
        nameTagger: NLTagger?
    ) -> (entry: RedactOCREntry, range: Range<String.Index>)? {
        let isLeft = avatar.midX < 0.35
        let isRight = avatar.midX > 0.65
        guard isLeft || isRight else { return nil }

        let candidates = entries.filter { entry in
            isLeft
                ? isRightOf(avatar: avatar, textRect: entry.rect)
                : isLeftOf(avatar: avatar, textRect: entry.rect)
        }.sorted { a, b in
            isLeft ? a.rect.minX < b.rect.minX : a.rect.maxX > b.rect.maxX
        }

        var sawRoleBadge = false
        for entry in candidates {
            let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if isRoleBadgeOnly(trimmed) {
                sawRoleBadge = true
                continue
            }
            guard let range = nicknameRangeStrippingRoleBadge(in: entry.text) else { continue }
            let nick = String(entry.text[range])
            guard !isNonNicknameSystemText(nick),
                  classifySensitiveText(nick, nameTagger: nameTagger) == nil else { continue }
            let strippedInlineBadge = entry.text[range].count < trimmed.count
            if sawRoleBadge || strippedInlineBadge { return (entry, range) }
            if isLeft, context.hasChatAvatars,
               isWeChatGroupNickname(entry: entry, nickname: nick, avatar: avatar, allEntries: entries) {
                return (entry, range)
            }
        }
        return nil
    }

    static func isWeChatGroupNickname(
        entry: RedactOCREntry,
        nickname: String,
        avatar: CGRect,
        allEntries: [RedactOCREntry]
    ) -> Bool {
        let sentencePunctuation = CharacterSet(charactersIn: "，。！？；：|、")
        guard (1...20).contains(nickname.count),
              nickname.unicodeScalars.allSatisfy({ !sentencePunctuation.contains($0) }),
              entry.rect.minY <= avatar.minY + avatar.height * 0.25,
              entry.rect.midY <= avatar.minY + avatar.height * 0.45,
              entry.rect.height <= max(avatar.height * 0.62, 0.030),
              entry.rect.width <= 0.45 else {
            return false
        }
        let sitsAboveMid = entry.rect.midY <= avatar.minY + avatar.height * 0.32
        let hasBubbleBelow = allEntries.contains { other in
            guard other.rect != entry.rect else { return false }
            return other.rect.minY >= entry.rect.maxY - avatar.height * 0.10
                && other.rect.minY <= avatar.maxY + avatar.height * 0.90
                && other.rect.minX >= avatar.maxX - 0.02
        }
        return sitsAboveMid || hasBubbleBelow
    }

    static func isRightOf(avatar: CGRect, textRect: CGRect) -> Bool {
        let minAllowedX = avatar.maxX - avatar.width * 0.15
        let maxAllowedX = avatar.maxX + max(0.34, avatar.width * 3.8)
        guard textRect.minX >= minAllowedX, textRect.minX <= maxAllowedX else { return false }
        return inAvatarHeaderBand(avatar: avatar, textRect: textRect)
    }

    static func isLeftOf(avatar: CGRect, textRect: CGRect) -> Bool {
        let maxAllowedX = avatar.minX + avatar.width * 0.15
        let minAllowedX = avatar.minX - max(0.40, avatar.width * 4.5)
        guard textRect.maxX <= maxAllowedX, textRect.minX >= minAllowedX else { return false }
        return inAvatarHeaderBand(avatar: avatar, textRect: textRect)
    }

    static func inAvatarHeaderBand(avatar: CGRect, textRect: CGRect) -> Bool {
        let minY = avatar.minY - avatar.height * 0.25
        let maxY = avatar.minY + avatar.height * 0.40
        let reasonableHeight = textRect.height <= max(avatar.height * 0.62, 0.032)
        return textRect.midY >= minY && textRect.midY <= maxY && reasonableHeight
    }
}
