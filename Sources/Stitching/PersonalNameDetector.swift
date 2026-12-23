// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import NaturalLanguage

/// Zero-dependency personal name detector combining explicit field prefixes with offline `NLTagger` validation.
enum PersonalNameDetector {

    nonisolated(unsafe) private static let labeledNameRegex = #/(?:真实姓名|姓名|收件人|收货人|寄件人|联系人|户名|持卡人|开户人|付款人|收款人|买家|卖家|申请人|办理人|乘车人|旅客|转账给)(?:(\s*[:：]\s*)|[ \t]+)([\u{4E00}-\u{9FFF}·]{2,12}|\p{Lu}[\p{L} .’'-]{1,32})/#

    nonisolated(unsafe) private static let englishNameRegex: Regex<Substring> = #/^(?:\p{Lu}(?:['’]\p{Lu}\p{Ll}+|\p{Ll}+['’-]\p{Lu}?\p{Ll}+)|(?:\p{Lu}\.|\p{Lu}(?:['’]\p{Lu})?\p{Ll}+(?:['’-]\p{Lu}?\p{Ll}+)*)(?: (?:\p{Lu}\.|\p{Lu}(?:['’]\p{Lu})?\p{Ll}+(?:['’-]\p{Lu}?\p{Ll}+)*)){1,3})$/#

    private static let compoundSurnames: Set<String> = [
        "欧阳", "上官", "司马", "诸葛", "东方", "皇甫", "尉迟", "公孙",
        "慕容", "夏侯", "宇文", "长孙", "司徒", "司空", "端木", "令狐",
    ]
    private static let commonSurnames: Set<Character> = Set(
        "王李张刘陈杨黄赵吴周徐孙马朱胡郭何林高罗郑梁谢宋唐许邓韩冯曹彭曾肖田董袁潘于蒋蔡余杜叶程苏魏吕丁任沈姚卢姜崔钟谭陆汪范金石廖贾夏韦付方白邹孟熊秦邱江尹薛闫段雷侯龙史陶黎贺顾毛郝龚邵万钱严覃武戴莫孔向汤"
        + "常康施文牛樊葛邢安齐易乔伍庞颜倪庄聂章鲁岳翟殷詹申欧耿关兰焦俞左柳甘祝包宁尚符舒阮柯纪梅童凌毕季裴霍涂成苗谷盛曲翁冉骆蓝路游辛靳管柴蒙鲍华喻祁蒲房滕屈饶解牟艾尤阳时穆农司卓古吉缪简车项连芦麦褚娄窦戚岑景党宫费冷晏席卫米柏宗瞿桂全佟应臧闵苟邬边卞姬师和仇栾隋商刁沙荣巫寇桑郎甄丛仲虞敖巩明佘池查麻苑迟"
    )
    private static let chineseStopwords: Set<String> = [
        "中国", "北京", "上海", "深圳", "广州", "杭州", "成都", "南京", "武汉", "重庆",
        "微信", "支付", "支付宝", "银行", "先生", "女士", "小姐", "经理", "老师", "同学",
        "朋友", "大家", "我们", "你们", "他们", "自己", "用户", "客服", "管理员", "群主",
        "开发", "测试", "项目", "版本", "文档", "系统", "设计", "分析", "需求", "截图",
        "录屏", "马赛克", "公司", "集团", "科技", "信息", "服务", "中心", "学院", "大学",
        "医院", "学校", "平台", "账号", "密码", "验证码", "快递", "订单", "商品", "金额",
        "手机", "电话", "地址", "时间", "日期", "今天", "昨天", "明天", "上午", "下午",
        "晚上", "凌晨", "管理", "控制", "协作", "并发", "容量", "电脑", "自然", "语言",
        "编程", "指令", "团队", "敏捷", "进度", "观察", "职场", "蜂群",
    ]

    /// Detects high-confidence personal names not overlapping `occupied` ranges.
    static func detectNames(
        in text: String,
        excluding occupied: [Range<String.Index>],
        tagger: NLTagger? = nil
    ) -> [SensitiveTextMatch] {
        guard !text.isEmpty else { return [] }
        var matches: [SensitiveTextMatch] = []
        collectLabeledNames(in: text, excluding: occupied, into: &matches)
        let activeTagger = tagger ?? NLTagger(tagSchemes: [.nameType])
        collectTaggedNames(in: text, excluding: occupied, tagger: activeTagger, into: &matches)
        return matches.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    static func isPlausibleChineseName(_ candidate: String) -> Bool {
        let count = candidate.count
        guard !chineseStopwords.contains(candidate) else { return false }
        if candidate.contains("·") {
            return isPlausibleMiddleDotChineseName(candidate)
        }
        guard (2...4).contains(count),
              candidate.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }) else {
            return false
        }
        if count >= 3 && compoundSurnames.contains(String(candidate.prefix(2))) {
            return true
        }
        guard let first = candidate.first else { return false }
        return commonSurnames.contains(first)
    }

    static func isPlausibleEnglishName(_ candidate: String) -> Bool {
        candidate.wholeMatch(of: englishNameRegex) != nil
    }
}

// MARK: - Private Passes

private extension PersonalNameDetector {

    static func isPlausibleMiddleDotChineseName(_ candidate: String) -> Bool {
        guard (2...12).contains(candidate.count),
              !candidate.hasPrefix("·"),
              !candidate.hasSuffix("·"),
              !candidate.contains("··") else {
            return false
        }
        return candidate.unicodeScalars.allSatisfy { scalar in
            scalar.value == 0x00B7 || (0x4E00...0x9FFF).contains(scalar.value)
        }
    }

    static func collectLabeledNames(
        in text: String,
        excluding occupied: [Range<String.Index>],
        into matches: inout [SensitiveTextMatch]
    ) {
        for found in text.matches(of: labeledNameRegex) {
            let hasColon = found.1 != nil
            let rawRange = found.2.startIndex..<found.2.endIndex
            guard let range = trimTrailingPunctuation(in: text, range: rawRange),
                  !overlapsAny(range, occupied),
                  !matches.contains(where: { $0.range.overlaps(range) }) else {
                continue
            }
            let sub = String(text[range])
            guard sub.count >= 2, !chineseStopwords.contains(sub) else { continue }
            if !hasColon {
                guard isPlausibleChineseName(sub) || isPlausibleEnglishName(sub) else { continue }
            }
            matches.append(SensitiveTextMatch(category: .name, range: range, substring: sub))
        }
    }

    static func collectTaggedNames(
        in text: String,
        excluding occupied: [Range<String.Index>],
        tagger: NLTagger,
        into matches: inout [SensitiveTextMatch]
    ) {
        tagger.string = text
        let options: NLTagger.Options = [.omitPunctuation, .omitWhitespace, .joinNames]
        let full = text.startIndex..<text.endIndex
        tagger.enumerateTags(in: full, unit: .word, scheme: .nameType, options: options) { tag, tokenRange in
            guard tag == .personalName,
                  !overlapsAny(tokenRange, occupied),
                  !matches.contains(where: { $0.range.overlaps(tokenRange) }) else {
                return true
            }
            let sub = String(text[tokenRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard isPlausibleChineseName(sub) || isPlausibleEnglishName(sub) else { return true }
            matches.append(SensitiveTextMatch(category: .name, range: tokenRange, substring: sub))
            return true
        }
    }

    static func trimTrailingPunctuation(in text: String, range: Range<String.Index>) -> Range<String.Index>? {
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,;:!?。，；：！？"))
        var start = range.lowerBound
        var end = range.upperBound
        while start < end, let scalar = text[start].unicodeScalars.first, trimSet.contains(scalar) {
            start = text.index(after: start)
        }
        while end > start {
            let prev = text.index(before: end)
            guard let scalar = text[prev].unicodeScalars.first, trimSet.contains(scalar) else { break }
            end = prev
        }
        return start < end ? start..<end : nil
    }

    static func overlapsAny(_ range: Range<String.Index>, _ others: [Range<String.Index>]) -> Bool {
        others.contains { $0.overlaps(range) }
    }
}
