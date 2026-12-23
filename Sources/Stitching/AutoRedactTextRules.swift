// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Compile-time checked regex rules, checksum validators, and text heuristics for auto-redaction.
enum AutoRedactTextRules {

    // Compile-time checked regex literals are immutable after initialization; Swift 6.0 lacks Regex: Sendable.
    nonisolated(unsafe) static let emailRegex: Regex<Substring> = #/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,24}/#

    nonisolated(unsafe) static let idCardRegex: Regex<Substring> = #/(?:[1-9][0-9]{5}(?:19|20)[0-9]{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12][0-9]|3[01])[0-9]{3}[0-9Xx]|[1-9][0-9]{2}[*＊]{11}[0-9]{3}[0-9Xx]|[1-9][0-9]{5}[*＊]{10}[0-9][0-9Xx]|[1-9][0-9]{5}[*＊]{8}[0-9]{3}[0-9Xx]|[1-9][0-9]{5}[0-9]{4}[*＊]{4}[0-9]{3}[0-9Xx])(?![0-9A-Za-z])/#

    nonisolated(unsafe) static let maskedBankCardRegex: Regex<Substring> = #/(?:[0-9]{4}[ -]?[*＊]{4}[ -]?[*＊]{4}[ -]?[0-9]{4}|6[0-9]{3}\s*[*＊]+\s*[0-9]{4})(?![0-9])/#

    nonisolated(unsafe) static let bankCardRegex: Regex<Substring> = #/[0-9](?:[ -]?[0-9]){14,18}(?![0-9])/#

    // Match both digit widths in place: Vision needs ranges into the original OCR string.
    nonisolated(unsafe) static let phoneRegex: Regex<Substring> = #/(?:(?:[+＋]?[8８][6６][ -]?)?[1１][3-9３-９][0-9０-９][ -]?(?:[0-9０-９]{4}|[*＊]{4})[ -]?[0-9０-９]{4}|[0０][0-9０-９]{2,3}[ -]?[0-9０-９]{7,8})(?![0-9０-９])/#

    nonisolated(unsafe) static let amountRegex: Regex<Substring> = #/(?:(?:HK\$|RMB|CNY|USD)|[¥￥$€£])\s*[-+]?\s*[0-9][0-9,]*(?:\.[0-9]{1,2})?(?:\s*(?:万元|万|亿元|亿))?|[0-9][0-9,]*(?:\.[0-9]{1,2})?\s*(?:万元|亿元|元|亿|美元|港币)/#

    nonisolated(unsafe) static let mentionRegex: Regex<Substring> = #/@[\u{4E00}-\u{9FFF}A-Za-z0-9_\-]{1,20}/#

    nonisolated(unsafe) static let pureRoleBadgeRegex: Regex<Substring> = #/^(?:[\[【(]?(?:(?:LV|Lv|lv)\.?\s*[0-9]{1,3}|群主|管理员|房管|SVIP|VIP|官方|机器人|BOT|MOD|ADMIN|青铜|白银|黄金|铂金|钻石|星耀|王者|传奇|传说|精灵|潜水|冒泡|吐槽|活跃|话痨)[\]】)]?\s*)+$/#

    nonisolated(unsafe) static let leadingRoleBadgeRegex: Regex<Substring> = #/^(?:[\[【(]?(?:(?:LV|Lv|lv)\.?\s*[0-9]{1,3}|群主|管理员|房管|SVIP|VIP|官方|机器人|BOT|MOD|ADMIN|青铜|白银|黄金|铂金|钻石|星耀|王者|传奇|传说|精灵|潜水|冒泡|吐槽|活跃|话痨)[\]】)]?\s+)+/#

    nonisolated(unsafe) static let timestampRegex: Regex<Substring> = #/^(?:今天|昨天|前天|上午|下午|晚上|凌晨|傍晚|星期[一二三四五六日天]|周[一二三四五六日天]|[0-9]{1,2}:[0-9]{2}|[0-9]{4}[-/年][0-9]{1,2}[-/月][0-9]{1,2}日?|[0-9]{1,2}月[0-9]{1,2}日)(?:\s*(?:上午|下午|晚上|凌晨)?\s*[0-9]{1,2}:[0-9]{2})?$/#

    nonisolated(unsafe) static let statusBarRegex: Regex<Substring> = #/(?i)^(?:5GA?|4G|3G|LTE|Wi-?Fi|中国移动|中国联通|中国电信|[0-9]{1,3}%)$/#

    nonisolated(unsafe) static let explicitChatCountSuffixRegex: Regex<Substring> = #/[（(][0-9]{1,5}[)）]$/#

    private static let gregorianCalendar = Calendar(identifier: .gregorian)

    private static let nonChatPageTitles: Set<String> = [
        "设置", "通用", "隐私", "隐私与安全性", "通知", "账单", "账单详情", "订单", "订单详情", "订单确认",
        "支付", "支付成功", "付款成功", "搜索", "发现", "通讯录", "我的", "相册", "所有照片",
        "详情", "更多", "帮助", "关于", "首页", "Settings", "General", "Privacy", "Details", "Search",
    ]

    private static let explicitChatSuffixes = ["群", "交流群", "工作群", "讨论组", "聊天", "频道"]

    static func isValidOrMaskedChineseIDCard(_ raw: String) -> Bool {
        if raw.contains("*") || raw.contains("＊") {
            return raw.count == 18
        }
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

    static func isValidOrMaskedBankCard(_ raw: String) -> Bool {
        if raw.contains("*") || raw.contains("＊") {
            return raw.wholeMatch(of: maskedBankCardRegex) != nil
        }
        return isValidBankCard(raw)
    }

    static func isValidBankCard(_ raw: String) -> Bool {
        let digits = raw.filter(\.isNumber)
        guard (15...19).contains(digits.count) else { return false }
        if digits.count == 15 {
            guard digits.hasPrefix("34") || digits.hasPrefix("37") else { return false }
        } else {
            guard hasRecognizedBankPrefix(digits) else { return false }
        }
        return passesLuhn(digits)
    }

    static func isNonChatPageTitle(_ text: String) -> Bool {
        nonChatPageTitles.contains(text)
    }

    static func hasExplicitChatTitleIndicator(_ text: String) -> Bool {
        if explicitChatSuffixes.contains(where: text.hasSuffix) { return true }
        return text.contains(explicitChatCountSuffixRegex)
    }

    static func hasNonAlnumLead(in text: String, before start: String.Index) -> Bool {
        guard start > text.startIndex else { return true }
        let prev = text[text.index(before: start)]
        return !(isASCIIDigit(prev) || isASCIILetter(prev))
    }

    static func hasNonDigitLead(in text: String, before start: String.Index) -> Bool {
        guard start > text.startIndex else { return true }
        let previous = text[text.index(before: start)]
        return !isASCIIDigit(previous) && !("０"..."９").contains(previous)
    }

    static func hasValidAmountLead(in text: String, range: Range<String.Index>) -> Bool {
        guard range.lowerBound > text.startIndex, let first = text[range].first else { return true }
        let prev = text[text.index(before: range.lowerBound)]
        if isASCIILetter(first) { return !isASCIILetter(prev) }
        if isASCIIDigit(first) { return !isASCIIDigit(prev) && prev != "." }
        return true
    }

    static func hasValidMentionLead(in text: String, before start: String.Index) -> Bool {
        guard start > text.startIndex else { return true }
        let prev = text[text.index(before: start)]
        let emailLocalChars = "._%+-"
        return !(isASCIIDigit(prev) || isASCIILetter(prev) || emailLocalChars.contains(prev))
    }
}

// MARK: - Private Validation Helpers

private extension AutoRedactTextRules {

    static func isASCIIDigit(_ ch: Character) -> Bool {
        ch.isASCII && ch.isNumber
    }

    static func isASCIILetter(_ ch: Character) -> Bool {
        guard let ascii = ch.asciiValue else { return false }
        return (65...90).contains(ascii) || (97...122).contains(ascii)
    }

    static func isValidDate(year: Int, month: Int, day: Int) -> Bool {
        guard (1900...2100).contains(year), (1...12).contains(month), day >= 1 else { return false }
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        guard let date = gregorianCalendar.date(from: comps) else { return false }
        let check = gregorianCalendar.dateComponents([.year, .month, .day], from: date)
        return check.year == year && check.month == month && check.day == day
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
}
