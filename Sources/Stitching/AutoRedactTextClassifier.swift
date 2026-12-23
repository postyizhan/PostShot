// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import Foundation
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

/// Pure text classification, checksum validation, role-badge stripping, and bidirectional nickname rules.
enum AutoRedactTextClassifier {

    private static let emailRegex = try? NSRegularExpression(
        pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,24}"#
    )
    private static let idCardRegex = try? NSRegularExpression(
        pattern: #"(?<![\dA-Za-z])[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx](?![\dA-Za-z])|(?<![\dA-Za-z])[1-9]\d{5}(?:\*{8}|\d{4}\*{4})\d{3}[\dXx](?![\dA-Za-z])"#
    )
    private static let bankCardRegex = try? NSRegularExpression(
        pattern: #"(?<!\d)\d(?:[ -]?\d){15,18}(?!\d)"#
    )
    private static let phoneRegex = try? NSRegularExpression(
        pattern: #"(?<!\d)1[3-9]\d(?:[ -]?\d{4}){2}(?!\d)|(?<!\d)1[3-9]\d[ -]?\*{4}[ -]?\d{4}(?!\d)"#
    )
    private static let amountRegex = try? NSRegularExpression(
        pattern: #"[¥￥$€]\s*\d[\d,]*(?:\.\d{1,2})?|(?<![\d.])\d[\d,]*(?:\.\d{1,2})?\s*(?:元|美元|港币)"#
    )
    private static let mentionRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9._%+-])@[\u4E00-\u9FFFA-Za-z0-9_\-]{1,20}"#
    )
    private static let pureRoleBadgeRegex = try? NSRegularExpression(
        pattern: #"^(?:[\[【(]?(?:(?:LV|Lv|lv)\.?\s*\d{1,3}|群主|管理员|房管|SVIP|VIP|官方|机器人|BOT|MOD|ADMIN|青铜|白银|黄金|铂金|钻石|星耀|王者|传奇|传说|精灵|潜水|冒泡|吐槽|活跃|话痨)[\]】)]?\s*)+$"#,
        options: []
    )
    private static let leadingRoleBadgeRegex = try? NSRegularExpression(
        pattern: #"^(?:[\[【(]?(?:(?:LV|Lv|lv)\.?\s*\d{1,3}|群主|管理员|房管|SVIP|VIP|官方|机器人|BOT|MOD|ADMIN|青铜|白银|黄金|铂金|钻石|星耀|王者|传奇|传说|精灵|潜水|冒泡|吐槽|活跃|话痨)[\]】)]?\s+)+"#
    )
    private static let timestampRegex = try? NSRegularExpression(
        pattern: #"^(?:今天|昨天|前天|上午|下午|晚上|凌晨|傍晚|星期[一二三四五六日天]|周[一二三四五六日天]|\d{1,2}:\d{2}|\d{4}[-/年]\d{1,2}[-/月]\d{1,2}日?|\d{1,2}月\d{1,2}日)(?:\s*(?:上午|下午|晚上|凌晨)?\s*\d{1,2}:\d{2})?$"#
    )
    private static let statusBarRegex = try? NSRegularExpression(
        pattern: #"^(?:5GA?|4G|3G|LTE|Wi-?Fi|中国移动|中国联通|中国电信|\d{1,3}%)$"#,
        options: [.caseInsensitive]
    )

    /// Returns all non-overlapping high-confidence sensitive matches in priority order.
    static func classifySensitiveMatches(in text: String) -> [SensitiveTextMatch] {
        guard !text.isEmpty else { return [] }
        var matches: [SensitiveTextMatch] = []
        collect(emailRegex, category: .email, in: text, into: &matches)
        collect(idCardRegex, category: .idCard, in: text, validator: isValidOrMaskedChineseIDCard, into: &matches)
        collect(bankCardRegex, category: .bankCard, in: text, validator: isValidBankCard, into: &matches)
        collect(phoneRegex, category: .phone, in: text, into: &matches)
        collect(amountRegex, category: .amount, in: text, into: &matches)
        collect(mentionRegex, category: .nickname, in: text, validator: { !$0.hasSuffix("@") }, into: &matches)
        matches.append(contentsOf: PersonalNameDetector.detectNames(in: text, excluding: matches.map(\.range)))
        return matches.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    static func classifySensitiveText(_ text: String) -> AutoRedactCategory? {
        classifySensitiveMatches(in: text).first?.category
    }

    static func isRoleBadgeOnly(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let regex = pureRoleBadgeRegex else { return false }
        let full = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        return regex.firstMatch(in: trimmed, range: full) != nil
    }

    /// Strips leading QQ/group level badges (e.g. `"LV17 管理员 斑夏"` → `"斑夏"`).
    static func nicknameRangeStrippingRoleBadge(in text: String) -> Range<String.Index>? {
        let trimmedStart = text.firstIndex(where: { !$0.isWhitespace }) ?? text.endIndex
        guard trimmedStart < text.endIndex else { return nil }
        let trimmedEnd = text[trimmedStart...].lastIndex(where: { !$0.isWhitespace }).map { text.index(after: $0) } ?? text.endIndex
        let trimmed = String(text[trimmedStart..<trimmedEnd])
        guard !isRoleBadgeOnly(trimmed) else { return nil }

        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        if let regex = leadingRoleBadgeRegex,
           let match = regex.firstMatch(in: trimmed, range: nsRange),
           let badgeRange = Range(match.range, in: trimmed) {
            let offset = trimmed.distance(from: trimmed.startIndex, to: badgeRange.upperBound)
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
        let full = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        if timestampRegex?.firstMatch(in: trimmed, range: full) != nil { return true }
        if statusBarRegex?.firstMatch(in: trimmed, range: full) != nil { return true }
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
        resolveSubRect: (RedactOCREntry, Range<String.Index>) -> CGRect
    ) -> [AutoRedactRegion] {
        let context = ChatLayoutContext.from(avatarRects: avatarRects)
        var results: [AutoRedactRegion] = []
        for avatar in avatarRects {
            if let hit = bestSpeakerNickname(for: avatar, in: entries, context: context) {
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
            hasChatAvatars: context.hasChatAvatars
        ) {
            if let range = nicknameRangeStrippingRoleBadge(in: entry.text) {
                let rect = resolveSubRect(entry, range)
                results.append(AutoRedactRegion(category: .nickname, normalizedRect: rect, matchedText: String(entry.text[range])))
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
        hasChatAvatars: Bool = false
    ) -> Bool {
        guard imageWidth > 0, imageHeight > 0 else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...24).contains(trimmed.count),
              !isRoleBadgeOnly(trimmed),
              !isNonNicknameSystemText(trimmed),
              !isNonChatPageTitle(trimmed),
              classifySensitiveText(trimmed) == nil else {
            return false
        }
        if !hasChatAvatars && !hasExplicitChatTitleIndicator(trimmed) {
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

// MARK: - Private Validators & Geometry

private extension AutoRedactTextClassifier {

    static func collect(
        _ regex: NSRegularExpression?,
        category: AutoRedactCategory,
        in text: String,
        validator: ((String) -> Bool)? = nil,
        into matches: inout [SensitiveTextMatch]
    ) {
        guard let regex else { return }
        let full = NSRange(text.startIndex..<text.endIndex, in: text)
        for found in regex.matches(in: text, range: full) {
            guard let range = Range(found.range, in: text) else { continue }
            guard !matches.contains(where: { $0.range.overlaps(range) }) else { continue }
            let sub = String(text[range])
            if let validator, !validator(sub) { continue }
            matches.append(SensitiveTextMatch(category: category, range: range, substring: sub))
        }
    }

    static func isValidOrMaskedChineseIDCard(_ raw: String) -> Bool {
        if raw.contains("*") { return raw.count == 18 }
        return isValidChineseIDCard(raw)
    }

    static func isValidChineseIDCard(_ raw: String) -> Bool {
        let chars = Array(raw.uppercased())
        guard chars.count == 18 else { return false }
        guard let year = Int(String(chars[6...9])),
              let month = Int(String(chars[10...11])),
              let day = Int(String(chars[12...13])),
              isValidDate(year: year, month: month, day: day) else {
            return false
        }
        let weights = [7, 9, 10, 5, 8, 4, 2, 1, 6, 3, 7, 9, 10, 5, 8, 4, 2]
        let checksumTable: [Character] = ["1", "0", "X", "9", "8", "7", "6", "5", "4", "3", "2"]
        var total = 0
        for i in 0..<17 {
            guard let digit = chars[i].wholeNumberValue else { return false }
            total += digit * weights[i]
        }
        return checksumTable[total % 11] == chars[17]
    }

    static func isValidDate(year: Int, month: Int, day: Int) -> Bool {
        guard (1900...2100).contains(year), (1...12).contains(month), day >= 1 else { return false }
        var comps = DateComponents()
        comps.year = year; comps.month = month; comps.day = day
        let cal = Calendar(identifier: .gregorian)
        guard let date = cal.date(from: comps) else { return false }
        let check = cal.dateComponents([.year, .month, .day], from: date)
        return check.year == year && check.month == month && check.day == day
    }

    static func isValidBankCard(_ raw: String) -> Bool {
        let digits = raw.filter(\.isNumber)
        guard (16...19).contains(digits.count) else { return false }
        guard hasRecognizedBankPrefix(digits) else { return false }
        return passesLuhn(digits)
    }

    static func hasRecognizedBankPrefix(_ digits: String) -> Bool {
        if digits.hasPrefix("62") || digits.hasPrefix("4") || digits.hasPrefix("34")
            || digits.hasPrefix("37") || digits.hasPrefix("35") {
            return true
        }
        if let p2 = Int(digits.prefix(2)), (51...55).contains(p2) { return true }
        if let p4 = Int(digits.prefix(4)), (2221...2720).contains(p4) { return true }
        return false
    }

    static func passesLuhn(_ digits: String) -> Bool {
        let nums = digits.compactMap(\.wholeNumberValue).reversed()
        var sum = 0
        for (idx, value) in nums.enumerated() {
            if idx % 2 == 1 {
                let doubled = value * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += value
            }
        }
        return sum % 10 == 0
    }

    private static let nonChatPageTitles: Set<String> = [
        "设置", "通用", "隐私", "隐私与安全性", "通知", "账单", "账单详情", "订单", "订单详情", "订单确认",
        "支付", "支付成功", "付款成功", "搜索", "发现", "通讯录", "我的", "相册", "所有照片",
        "详情", "更多", "帮助", "关于", "首页", "Settings", "General", "Privacy", "Details", "Search"
    ]

    private static let explicitChatSuffixes = ["群", "交流群", "工作群", "讨论组", "聊天", "频道"]

    static func isNonChatPageTitle(_ text: String) -> Bool {
        nonChatPageTitles.contains(text)
    }

    static func hasExplicitChatTitleIndicator(_ text: String) -> Bool {
        if explicitChatSuffixes.contains(where: text.hasSuffix) { return true }
        return text.range(of: #"[（(]\d{1,5}[)）]$"#, options: .regularExpression) != nil
    }

    static func bestSpeakerNickname(
        for avatar: CGRect,
        in entries: [RedactOCREntry],
        context: ChatLayoutContext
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
            guard !isNonNicknameSystemText(nick), classifySensitiveText(nick) == nil else { continue }
            let strippedInlineBadge = entry.text[range].count < trimmed.count
            if sawRoleBadge || strippedInlineBadge { return (entry, range) }
            if isLeft, context.hasChatAvatars,
               isWeChatGroupNickname(entry: entry, nickname: nick, avatar: avatar, allEntries: entries) {
                return (entry, range)
            }
        }
        return nil
    }

    private static func isWeChatGroupNickname(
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
