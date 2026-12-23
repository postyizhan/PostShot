// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreGraphics
import XCTest
@testable import PostShot

/// Deterministic tests for `ChatAvatarDetector`, `AutoRedactTextClassifier`, and face/avatar deduplication.
final class ChatAvatarAndAutoRedactTests: XCTestCase {

    // MARK: - Synthetic Chat Builders

    private func makeSyntheticChatImage(
        width: Int = 400,
        height: Int = 800,
        darkMode: Bool,
        leftAvatars: [CGRect],
        rightAvatars: [CGRect],
        interiorBubbles: [CGRect] = [],
        sharpSquareAvatars: Bool = false
    ) -> CGImage {
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: width * 4,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        if darkMode {
            ctx.setFillColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1)
        } else {
            ctx.setFillColor(red: 0.94, green: 0.94, blue: 0.96, alpha: 1)
        }
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        for (idx, rect) in leftAvatars.enumerated() {
            drawAvatar(rect, in: ctx, circular: idx.isMultiple(of: 2), hue: (0.25, 0.58, 0.86), sharpSquare: sharpSquareAvatars)
        }
        for (idx, rect) in rightAvatars.enumerated() {
            drawAvatar(rect, in: ctx, circular: idx.isMultiple(of: 2), hue: (0.85, 0.42, 0.30), sharpSquare: sharpSquareAvatars)
        }
        for bubble in interiorBubbles {
            let r = CGRect(
                x: bubble.minX * CGFloat(width),
                y: CGFloat(height) - bubble.maxY * CGFloat(height),
                width: bubble.width * CGFloat(width),
                height: bubble.height * CGFloat(height)
            )
            ctx.setFillColor(red: 0.35, green: 0.80, blue: 0.45, alpha: 1)
            ctx.fill(r)
        }
        return ctx.makeImage()!
    }

    private func drawAvatar(
        _ normRect: CGRect, in ctx: CGContext, circular: Bool,
        hue: (CGFloat, CGFloat, CGFloat), sharpSquare: Bool
    ) {
        let width = ctx.width, height = ctx.height
        let r = CGRect(
            x: normRect.minX * CGFloat(width),
            y: CGFloat(height) - normRect.maxY * CGFloat(height),
            width: normRect.width * CGFloat(width),
            height: normRect.height * CGFloat(height)
        )
        ctx.saveGState()
        if sharpSquare {
            ctx.addRect(r)
        } else if circular {
            ctx.addEllipse(in: r)
        } else {
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 8, cornerHeight: 8, transform: nil))
        }
        ctx.clip()
        ctx.setFillColor(red: hue.0, green: hue.1, blue: hue.2, alpha: 1)
        ctx.fill(r)
        ctx.setFillColor(red: 1 - hue.0 * 0.4, green: 0.92, blue: 0.72, alpha: 1)
        ctx.fill(CGRect(x: r.minX, y: r.midY, width: r.width, height: r.height * 0.5))
        ctx.restoreGState()
    }

    // MARK: - ChatAvatarDetector

    func testChatAvatarDetectorFindsLightAndDarkNonFaceAvatarsAndIgnoresBubbles() {
        let leftExpected = [
            CGRect(x: 0.035, y: 0.14, width: 0.105, height: 0.0525),
            CGRect(x: 0.035, y: 0.42, width: 0.105, height: 0.0525),
            CGRect(x: 0.035, y: 0.70, width: 0.105, height: 0.0525),
        ]
        let rightExpected = [
            CGRect(x: 0.86, y: 0.28, width: 0.105, height: 0.0525),
            CGRect(x: 0.86, y: 0.56, width: 0.105, height: 0.0525),
        ]
        let bubbles = [
            CGRect(x: 0.19, y: 0.18, width: 0.52, height: 0.07),
            CGRect(x: 0.28, y: 0.32, width: 0.52, height: 0.06),
        ]

        for dark in [false, true] {
            let img = makeSyntheticChatImage(
                darkMode: dark,
                leftAvatars: leftExpected,
                rightAvatars: rightExpected,
                interiorBubbles: bubbles
            )
            let detected = ChatAvatarDetector.detectAvatars(in: img)
            XCTAssertEqual(detected.count, leftExpected.count + rightExpected.count, "darkMode=\(dark)")
            for target in leftExpected + rightExpected {
                let center = CGPoint(x: target.midX, y: target.midY)
                XCTAssertTrue(detected.contains { $0.contains(center) }, "Missed avatar \(target) darkMode=\(dark)")
            }
        }
    }

    // MARK: - Text Entity Validation (8 Categories)

    func testSensitiveTextClassifiesIDCardsBankCardsEmailsAndMentions() {
        // Valid GB 11643-1999 test ID card (11010519491231002X)
        let idMatches = AutoRedactTextClassifier.classifySensitiveMatches(in: "身份证 11010519491231002X")
        XCTAssertEqual(idMatches.map(\.category), [.idCard])
        XCTAssertEqual(idMatches.first?.substring, "11010519491231002X")

        // Bad checksum & impossible date must be rejected
        XCTAssertTrue(AutoRedactTextClassifier.classifySensitiveMatches(in: "110105194912310021").isEmpty)
        XCTAssertTrue(AutoRedactTextClassifier.classifySensitiveMatches(in: "110105199902300024").isEmpty)

        // Masked ID card accepted
        XCTAssertEqual(AutoRedactTextClassifier.classifySensitiveText("110105********002X"), .idCard)

        // Valid Visa Luhn test card & UnionPay 62 Luhn card
        XCTAssertEqual(AutoRedactTextClassifier.classifySensitiveText("4532 0151 1283 0366"), .bankCard)
        XCTAssertEqual(AutoRedactTextClassifier.classifySensitiveText("6222020200123456788"), .bankCard)

        // Non-Luhn 16-digit order number rejected
        XCTAssertNil(AutoRedactTextClassifier.classifySensitiveText("6222020200123456"))

        // Email vs @mention mutual exclusion
        let emailMatches = AutoRedactTextClassifier.classifySensitiveMatches(in: "联系 user.test@example.com")
        XCTAssertEqual(emailMatches.map(\.category), [.email])
        XCTAssertEqual(emailMatches.first?.substring, "user.test@example.com")

        let mentionMatches = AutoRedactTextClassifier.classifySensitiveMatches(in: "@驿站忆行 收到啦")
        XCTAssertEqual(mentionMatches.map(\.category), [.nickname])
        XCTAssertEqual(mentionMatches.first?.substring, "@驿站忆行")
    }

    // MARK: - Bidirectional Nicknames, Role Badges & Width-Normalized Top Title

    func testBidirectionalNicknamesSkipRoleBadgesAndStripInlinePrefix() {
        XCTAssertTrue(AutoRedactTextClassifier.isRoleBadgeOnly("LV17 管理员"))
        XCTAssertTrue(AutoRedactTextClassifier.isRoleBadgeOnly("LV81 群主"))
        XCTAssertTrue(AutoRedactTextClassifier.isRoleBadgeOnly("LV4 青铜"))
        XCTAssertFalse(AutoRedactTextClassifier.isRoleBadgeOnly("斑夏"))

        let merged = "LV17 管理员 斑夏"
        let strippedRange = AutoRedactTextClassifier.nicknameRangeStrippingRoleBadge(in: merged)
        XCTAssertEqual(strippedRange.map { String(merged[$0]) }, "斑夏")

        let leftAvatar = CGRect(x: 0.04, y: 0.25, width: 0.10, height: 0.05)
        let rightAvatar = CGRect(x: 0.86, y: 0.55, width: 0.10, height: 0.05)

        let entries: [RedactOCREntry] = [
            RedactOCREntry(text: "LV17 管理员", rect: CGRect(x: 0.16, y: 0.248, width: 0.14, height: 0.022), candidate: nil, bandY: 0, bandHeight: 1000),
            RedactOCREntry(text: "斑夏", rect: CGRect(x: 0.31, y: 0.248, width: 0.09, height: 0.024), candidate: nil, bandY: 0, bandHeight: 1000),
            RedactOCREntry(text: "LV81 群主", rect: CGRect(x: 0.70, y: 0.548, width: 0.14, height: 0.022), candidate: nil, bandY: 0, bandHeight: 1000),
            RedactOCREntry(text: "驿站忆行", rect: CGRect(x: 0.51, y: 0.548, width: 0.17, height: 0.024), candidate: nil, bandY: 0, bandHeight: 1000),
        ]

        let hits = AutoRedactTextClassifier.detectNicknameRegions(
            from: entries,
            avatarRects: [leftAvatar, rightAvatar],
            imageWidth: 1080,
            imageHeight: 2400,
            resolveSubRect: { entry, _ in entry.rect }
        )
        XCTAssertEqual(hits.map(\.matchedText), ["斑夏", "驿站忆行"])
    }

    func testTopChatTitleWorksOnTallMultiScreenStitchAndRejectsStatusBar() {
        let tallEntries: [RedactOCREntry] = [
            RedactOCREntry(text: "11:03", rect: CGRect(x: 0.08, y: 0.004, width: 0.12, height: 0.003), candidate: nil, bandY: 0, bandHeight: 11000),
            RedactOCREntry(text: "5GA", rect: CGRect(x: 0.76, y: 0.004, width: 0.08, height: 0.003), candidate: nil, bandY: 0, bandHeight: 11000),
            RedactOCREntry(text: "开发交流群", rect: CGRect(x: 0.34, y: 0.014, width: 0.32, height: 0.004), candidate: nil, bandY: 0, bandHeight: 11000),
        ]
        let hits = AutoRedactTextClassifier.detectNicknameRegions(
            from: tallEntries,
            avatarRects: [],
            imageWidth: 1080,
            imageHeight: 11000,
            resolveSubRect: { entry, _ in entry.rect }
        )
        XCTAssertEqual(hits.map(\.matchedText), ["开发交流群"])
    }

    func testFaceCoveredByAvatarIsMergedAndStandaloneFaceIsPreserved() {
        let avatar = AutoRedactRegion(category: .avatar, normalizedRect: CGRect(x: 0.04, y: 0.20, width: 0.10, height: 0.06))
        let faceInAvatar = AutoRedactRegion(category: .face, normalizedRect: CGRect(x: 0.055, y: 0.21, width: 0.07, height: 0.04))
        let standaloneFace = AutoRedactRegion(category: .face, normalizedRect: CGRect(x: 0.40, y: 0.50, width: 0.14, height: 0.08))

        let filtered = AutoRedactDetector.filterFacesCoveredByAvatars(
            faces: [faceInAvatar, standaloneFace],
            avatars: [avatar]
        )
        XCTAssertEqual(filtered, [standaloneFace])
    }

    func testOneOnOneDMSingleLineBubblesAreNotTaggedAsNicknames() {
        let rightDMAvatar = CGRect(x: 0.85, y: 0.20, width: 0.10, height: 0.05)
        let leftDMAvatar = CGRect(x: 0.05, y: 0.40, width: 0.10, height: 0.05)
        let entries: [RedactOCREntry] = [
            RedactOCREntry(text: "好呀晚上见", rect: CGRect(x: 0.60, y: 0.213, width: 0.22, height: 0.024), candidate: nil, bandY: 0, bandHeight: 1000),
            RedactOCREntry(text: "你到哪了", rect: CGRect(x: 0.18, y: 0.413, width: 0.22, height: 0.024), candidate: nil, bandY: 0, bandHeight: 1000),
        ]

        let dmHits = AutoRedactTextClassifier.detectNicknameRegions(
            from: entries,
            avatarRects: [rightDMAvatar, leftDMAvatar],
            imageWidth: 1080,
            imageHeight: 2400,
            resolveSubRect: { entry, _ in entry.rect }
        )
        XCTAssertTrue(dmHits.isEmpty)
    }

    func testMultiLineDMPinkBubbleAtAvatarTopIsNotTaggedAsNickname() {
        let rightDMAvatar = CGRect(x: 0.85, y: 0.16, width: 0.10, height: 0.05)
        let entries: [RedactOCREntry] = [
            RedactOCREntry(text: "01 | 需求分析：先说清楚要做什么", rect: CGRect(x: 0.20, y: 0.162, width: 0.60, height: 0.022), candidate: nil, bandY: 0, bandHeight: 1000),
            RedactOCREntry(text: "BV1XMCXzfEbm", rect: CGRect(x: 0.20, y: 0.192, width: 0.32, height: 0.020), candidate: nil, bandY: 0, bandHeight: 1000),
        ]

        let hits = AutoRedactTextClassifier.detectNicknameRegions(
            from: entries,
            avatarRects: [rightDMAvatar],
            imageWidth: 1080,
            imageHeight: 2400,
            resolveSubRect: { entry, _ in entry.rect }
        )
        XCTAssertTrue(hits.isEmpty)
    }

    func testPersonalNameDetectorMatchesLabeledNamesAndRejectsChatNoise() {
        let m1 = AutoRedactTextClassifier.classifySensitiveMatches(in: "姓名：张伟")
        XCTAssertEqual(m1.map(\.category), [.name])
        XCTAssertEqual(m1.first?.substring, "张伟")

        let m2 = AutoRedactTextClassifier.classifySensitiveMatches(in: "收件人：欧阳娜娜")
        XCTAssertEqual(m2.map(\.category), [.name])
        XCTAssertEqual(m2.first?.substring, "欧阳娜娜")

        let m3 = AutoRedactTextClassifier.classifySensitiveMatches(in: "联系人：Tim Cook")
        XCTAssertEqual(m3.map(\.category), [.name])
        XCTAssertEqual(m3.first?.substring, "Tim Cook")

        for noise in [
            "01 | 需求分析：先说清楚要做什么",
            "BV1XMCXzfEbm",
            "Git 到底是个啥",
            "Agent 协作",
            "北京微信科技公司",
        ] {
            let nameHits = AutoRedactTextClassifier.classifySensitiveMatches(in: noise).filter { $0.category == .name }
            XCTAssertTrue(nameHits.isEmpty, "Unexpected .name match in '\(noise)': \(nameHits.map(\.substring))")
        }

        XCTAssertTrue(PersonalNameDetector.isPlausibleChineseName("张伟"))
        XCTAssertTrue(PersonalNameDetector.isPlausibleChineseName("欧阳娜娜"))
        XCTAssertFalse(PersonalNameDetector.isPlausibleChineseName("微信"))
        XCTAssertFalse(PersonalNameDetector.isPlausibleEnglishName("Agent"))
        XCTAssertTrue(PersonalNameDetector.isPlausibleEnglishName("Tim Cook"))
    }

    // MARK: - Context-Gated WeChat Group Nicknames, Top Titles & Single-Avatar Fallback

    func testWeChatGroupChatDetectsLeftNicknamesAndIgnoresBubbles() {
        let avatar1 = CGRect(x: 0.04, y: 0.20, width: 0.10, height: 0.05)
        let avatar2 = CGRect(x: 0.04, y: 0.42, width: 0.10, height: 0.05)
        let entries: [RedactOCREntry] = [
            RedactOCREntry(text: "产品经理小王", rect: CGRect(x: 0.16, y: 0.195, width: 0.22, height: 0.018), candidate: nil, bandY: 0, bandHeight: 1000),
            RedactOCREntry(text: "今天三点开会讨论需求", rect: CGRect(x: 0.16, y: 0.222, width: 0.48, height: 0.022), candidate: nil, bandY: 0, bandHeight: 1000),
            RedactOCREntry(text: "Alice_Dev", rect: CGRect(x: 0.16, y: 0.415, width: 0.18, height: 0.018), candidate: nil, bandY: 0, bandHeight: 1000),
            RedactOCREntry(text: "好的，我先整理好接口文档。", rect: CGRect(x: 0.16, y: 0.443, width: 0.56, height: 0.022), candidate: nil, bandY: 0, bandHeight: 1000),
        ]

        let hits = AutoRedactTextClassifier.detectNicknameRegions(
            from: entries,
            avatarRects: [avatar1, avatar2],
            imageWidth: 1080,
            imageHeight: 2400,
            resolveSubRect: { entry, _ in entry.rect }
        )
        XCTAssertEqual(hits.map(\.matchedText), ["产品经理小王", "Alice_Dev"])
    }

    func testTopChatTitleSupportsFullAndNavBarOnlyHeadersWhenChatContextExists() {
        let chatAvatar = CGRect(x: 0.04, y: 0.30, width: 0.10, height: 0.05)
        let fullHeaderEntry = RedactOCREntry(
            text: "张三", rect: CGRect(x: 0.42, y: 0.068, width: 0.16, height: 0.018),
            candidate: nil, bandY: 0, bandHeight: 2400
        )
        let navOnlyEntry = RedactOCREntry(
            text: "张三", rect: CGRect(x: 0.42, y: 0.024, width: 0.16, height: 0.018),
            candidate: nil, bandY: 0, bandHeight: 2400
        )

        let fullHits = AutoRedactTextClassifier.detectNicknameRegions(
            from: [fullHeaderEntry],
            avatarRects: [chatAvatar],
            imageWidth: 1080,
            imageHeight: 2400,
            resolveSubRect: { entry, _ in entry.rect }
        )
        let navOnlyHits = AutoRedactTextClassifier.detectNicknameRegions(
            from: [navOnlyEntry],
            avatarRects: [chatAvatar],
            imageWidth: 1080,
            imageHeight: 2400,
            resolveSubRect: { entry, _ in entry.rect }
        )
        XCTAssertEqual(fullHits.map(\.matchedText), ["张三"])
        XCTAssertEqual(navOnlyHits.map(\.matchedText), ["张三"])
    }

    func testNonChatPageTitlesAreRejectedWithoutChatContext() {
        for title in ["设置", "账单详情", "订单确认", "通用"] {
            let entry = RedactOCREntry(
                text: title, rect: CGRect(x: 0.40, y: 0.068, width: 0.20, height: 0.018),
                candidate: nil, bandY: 0, bandHeight: 2400
            )
            let hits = AutoRedactTextClassifier.detectNicknameRegions(
                from: [entry],
                avatarRects: [],
                imageWidth: 1080,
                imageHeight: 2400,
                resolveSubRect: { entry, _ in entry.rect }
            )
            XCTAssertTrue(hits.isEmpty, "Non-chat title '\(title)' should not be tagged as nickname")
        }
    }

    func testSingleSquareAvatarAndAvatarWithMisalignedDistractorArePreserved() {
        let realAvatar = CGRect(x: 0.04, y: 0.30, width: 0.10, height: 0.05)
        let singleImg = makeSyntheticChatImage(
            darkMode: false, leftAvatars: [realAvatar], rightAvatars: [], sharpSquareAvatars: true
        )
        let singleDetected = ChatAvatarDetector.detectAvatars(in: singleImg)
        XCTAssertEqual(singleDetected.count, 1)
        XCTAssertTrue(singleDetected[0].contains(CGPoint(x: realAvatar.midX, y: realAvatar.midY)))

        let distractor = CGRect(x: 0.075, y: 0.62, width: 0.065, height: 0.0325)
        let mixedImg = makeSyntheticChatImage(darkMode: false, leftAvatars: [realAvatar, distractor], rightAvatars: [])
        let mixedDetected = ChatAvatarDetector.detectAvatars(in: mixedImg)
        XCTAssertEqual(mixedDetected.count, 1)
        XCTAssertTrue(mixedDetected[0].contains(CGPoint(x: realAvatar.midX, y: realAvatar.midY)))
    }
}
