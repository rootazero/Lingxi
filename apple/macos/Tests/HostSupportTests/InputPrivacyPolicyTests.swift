import XCTest
@testable import HostSupport

/// v2 隐私策略的真实派生测试：全部断言 public `aiAllowed` / `learningAllowed`，
/// 不 mock、不依赖 AppKit。
final class InputPrivacyPolicyTests: XCTestCase {

    private func config(_ mutate: (inout LingxiConfiguration) -> Void = { _ in }) -> LingxiConfiguration {
        var value = LingxiConfiguration()
        mutate(&value)
        return value
    }

    // MARK: - 默认不改变既有行为

    func testDefaultConfigurationAndKnownBundleAllowsBoth() {
        let decision = InputPrivacyPolicy.evaluate(
            bundleID: "com.apple.TextEdit",
            isSecure: false,
            context: "hello world",
            configuration: .default)

        XCTAssertTrue(decision.aiAllowed)
        XCTAssertTrue(decision.learningAllowed)
        XCTAssertTrue(decision.restrictions.isEmpty)
        XCTAssertTrue(decision.isUnrestricted)
    }

    // MARK: - 未知 bundle 保守禁止

    func testMissingOrBlankBundleIsConservativelyDenied() {
        for bundleID in [nil, "", "   ", "\n"] as [String?] {
            let decision = InputPrivacyPolicy.evaluate(
                bundleID: bundleID,
                isSecure: false,
                context: "hello",
                configuration: .default)
            XCTAssertFalse(decision.aiAllowed, "bundle=\(String(describing: bundleID))")
            XCTAssertFalse(decision.learningAllowed, "bundle=\(String(describing: bundleID))")
            XCTAssertEqual(decision.restrictions, [.unknownBundle])
        }
    }

    // MARK: - 安全输入 / 隐私模式 / 暂停学习

    func testSecureInputDeniesBoth() {
        let decision = InputPrivacyPolicy.evaluate(
            bundleID: "com.apple.Safari",
            isSecure: true,
            context: "hello",
            configuration: .default)
        XCTAssertFalse(decision.aiAllowed)
        XCTAssertFalse(decision.learningAllowed)
        XCTAssertEqual(decision.restrictions, [.secureInput])
    }

    func testPrivacyModeDeniesBothEvenWithAllowlistedBundle() {
        let decision = InputPrivacyPolicy.evaluate(
            bundleID: "com.apple.TextEdit",
            isSecure: false,
            context: "hello",
            configuration: config { $0.privacyMode = true })
        XCTAssertFalse(decision.aiAllowed)
        XCTAssertFalse(decision.learningAllowed)
        XCTAssertTrue(decision.restrictions.contains(.privacyMode))
    }

    func testLearningPausedOnlyDeniesLearning() {
        let decision = InputPrivacyPolicy.evaluate(
            bundleID: "com.apple.TextEdit",
            isSecure: false,
            context: "hello",
            configuration: config { $0.learningPaused = true })
        XCTAssertTrue(decision.aiAllowed)
        XCTAssertFalse(decision.learningAllowed)
        XCTAssertEqual(decision.restrictions, [.learningPaused])
    }

    // MARK: - 按应用列表

    func testAIDisabledBundleOnlyDeniesAI() {
        let decision = InputPrivacyPolicy.evaluate(
            bundleID: "com.example.Bank",
            isSecure: false,
            context: "hello",
            configuration: config { $0.aiDisabledBundleIDs = ["com.example.Bank"] })
        XCTAssertFalse(decision.aiAllowed)
        XCTAssertTrue(decision.learningAllowed)
        XCTAssertEqual(decision.restrictions, [.aiAppDisabled])
    }

    func testLearningDisabledBundleOnlyDeniesLearning() {
        let decision = InputPrivacyPolicy.evaluate(
            bundleID: "com.example.Bank",
            isSecure: false,
            context: "hello",
            configuration: config { $0.learningDisabledBundleIDs = ["com.example.Bank"] })
        XCTAssertTrue(decision.aiAllowed)
        XCTAssertFalse(decision.learningAllowed)
        XCTAssertEqual(decision.restrictions, [.learningAppDisabled])
    }

    func testHistoryDisabledBundleDeniesLearning() {
        let decision = InputPrivacyPolicy.evaluate(
            bundleID: "com.example.Bank",
            isSecure: false,
            context: "hello",
            configuration: config { $0.historyDisabledBundleIDs = ["com.example.Bank"] })
        XCTAssertTrue(decision.aiAllowed)
        XCTAssertFalse(decision.learningAllowed)
        XCTAssertEqual(decision.restrictions, [.historyAppDisabled])
    }

    func testBundleListMatchingIsCaseAndWhitespaceInsensitive() {
        let decision = InputPrivacyPolicy.evaluate(
            bundleID: "  COM.Example.Bank\n",
            isSecure: false,
            context: "hello",
            configuration: config { $0.aiDisabledBundleIDs = ["com.example.bank ", "\n\nexample.org"] })
        XCTAssertFalse(decision.aiAllowed)
    }

    // MARK: - 敏感上下文（最小范围，不上传）

    func testAuthenticationTokenBlocksEvent() {
        let samples = [
            "Authorization: Bearer sk-live-abcdef123456",
            "my api_key=sk-abcdefghijklmnop",
            "ghp_0123456789abcdefghijklmnopqrstuvwx",
            "密码：hunter2"
        ]
        for sample in samples {
            let decision = InputPrivacyPolicy.evaluate(
                bundleID: "com.apple.TextEdit", isSecure: false, context: sample,
                configuration: .default)
            XCTAssertFalse(decision.aiAllowed, sample)
            XCTAssertFalse(decision.learningAllowed, sample)
            XCTAssertTrue(decision.sensitiveKinds.contains(.authenticationToken), sample)
        }
    }

    func testOneTimeCodeRequiresKeywordPlusDigits() {
        let blocked = ["验证码 839201", "您的验证码为 1234，请勿泄露", "OTP: 654321", "verification code 998877"]
        for sample in blocked {
            let decision = InputPrivacyPolicy.evaluate(
                bundleID: "com.apple.TextEdit", isSecure: false, context: sample,
                configuration: .default)
            XCTAssertFalse(decision.aiAllowed, sample)
            XCTAssertTrue(decision.sensitiveKinds.contains(.oneTimeCode), sample)
        }

        // 纯数字 / 中文手机号 / 订单号不因“是数字”就被拦。
        let allowed = ["123456", "13812345678", "订单号 13812345678", "2024 年收入 12345678 元"]
        for sample in allowed {
            let decision = InputPrivacyPolicy.evaluate(
                bundleID: "com.apple.TextEdit", isSecure: false, context: sample,
                configuration: .default)
            XCTAssertTrue(decision.aiAllowed, sample)
            XCTAssertTrue(decision.learningAllowed, sample)
            XCTAssertTrue(decision.sensitiveKinds.isEmpty, sample)
        }
    }

    func testPaymentCardUsesLuhn() {
        let valid = ["4111 1111 1111 1111", "5500005555555559", "卡号：6222021234567890128"]
        for sample in valid {
            let decision = InputPrivacyPolicy.evaluate(
                bundleID: "com.apple.TextEdit", isSecure: false, context: sample,
                configuration: .default)
            XCTAssertFalse(decision.aiAllowed, sample)
            XCTAssertTrue(decision.sensitiveKinds.contains(.paymentCard), sample)
        }

        let invalid = ["4111 1111 1111 1112", "1234567890123"]
        for sample in invalid {
            let kinds = InputPrivacyPolicy.sensitiveKinds(in: sample)
            XCTAssertFalse(kinds.contains(.paymentCard), sample)
        }
    }

    func testEmptyContextIsNotSensitive() {
        XCTAssertTrue(InputPrivacyPolicy.sensitiveKinds(in: nil).isEmpty)
        XCTAssertTrue(InputPrivacyPolicy.sensitiveKinds(in: "").isEmpty)
        XCTAssertTrue(InputPrivacyPolicy.sensitiveKinds(in: "普通中文输入 hello").isEmpty)
    }

    func testRestrictionsCombineWhenMultipleRulesHit() {
        let decision = InputPrivacyPolicy.evaluate(
            bundleID: "com.example.Bank",
            isSecure: false,
            context: "验证码 839201",
            configuration: config {
                $0.aiDisabledBundleIDs = ["com.example.Bank"]
                $0.learningPaused = true
            })
        XCTAssertFalse(decision.aiAllowed)
        XCTAssertFalse(decision.learningAllowed)
        XCTAssertTrue(decision.restrictions.contains(.aiAppDisabled))
        XCTAssertTrue(decision.restrictions.contains(.learningPaused))
        XCTAssertTrue(decision.restrictions.contains(.sensitiveContext))
    }

    // MARK: - 纯工具函数

    func testLuhnValid() {
        XCTAssertTrue(InputPrivacyPolicy.luhnValid([4, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1]))
        XCTAssertFalse(InputPrivacyPolicy.luhnValid([4, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2]))
    }
}
