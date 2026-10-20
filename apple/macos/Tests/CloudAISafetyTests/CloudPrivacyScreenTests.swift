// CloudPrivacyScreenTests.swift
//
// L2 发送前的本地敏感筛查（`CloudGatekeeper.sensitiveKinds(in:)`）：
// 只读真实 `AIL2Request.payload` 中已被上游限长的字段，不读宿主、不落盘、不联网。
// 命中即由 provider / gatekeeper 零 transport 关闭。

import AIHostBridge
import CloudAI
import Foundation
import HostSupport
import XCTest

private func screenDigest(_ byte: UInt8 = 0x11) -> [UInt8] {
    [UInt8](repeating: byte, count: 32)
}

private func screenRequest(contextSegments: [String] = [],
                           candidates: [String] = [],
                           normalizedPinyin: String = "nihao",
                           selectedPrefix: String = "") -> AIL2Request {
    let digest = screenDigest()
    let context = contextSegments.isEmpty ? nil : AIL2ContextRecord(
        segments: contextSegments.enumerated().map { index, text in
            AIL2ContextSegment(segment_id: UInt64(index + 1), text: text)
        })
    let stamp = AIL2RequestStamp(
        schema_version: 1, request_id: 9, session_id: 1, activation_id: 4,
        generation: 2, config_revision: 1, privacy_revision: 1,
        composition_revision: 1, raw_key_digest: digest, normalized_key_digest: digest,
        remaining_key_span: .init(start: 0, end: 2), selected_prefix_digest: digest,
        l1_revision: 1, l1_candidate_digest: digest, engine_instance: 1,
        dictionary_epoch: 1, scheme: "quanpin",
        association_mode: context == nil ? .disabledWithoutContext : .enabled,
        context_revision: context == nil ? 0 : 1, context_digest: digest)
    let payload = AIL2ProviderRequest(
        schema_version: 1, scheme: "quanpin", normalized_pinyin: normalizedPinyin,
        selected_prefix: selectedPrefix, remaining_key_digest: digest,
        association_mode: stamp.association_mode, context: context,
        l1_preview: candidates.enumerated().map { index, text in
            AIL2BoundedLocalCandidate(text: text, normalized_syllables: ["ni"],
                                      key_span: .init(start: 0, end: 2),
                                      source_digest: digest)
        })
    return AIL2Request(request_id: 9, generation: 2, deadline_ms: 1000,
                       privacy: .cloud, stamp: stamp, payload: payload)
}

final class CloudPrivacyScreenTests: XCTestCase {

    func testBearerTokenInContextIsSensitive() {
        let request = screenRequest(contextSegments: ["Authorization: Bearer abc123def456"])
        XCTAssertTrue(CloudGatekeeper.sensitiveKinds(in: request).contains(.authenticationToken))
    }

    func testAPIKeyInCandidateIsSensitive() {
        let request = screenRequest(candidates: ["sk-abcdefghijklmnop1234"])
        XCTAssertTrue(CloudGatekeeper.sensitiveKinds(in: request).contains(.authenticationToken))
    }

    func testOneTimeCodeInContextIsSensitive() {
        let request = screenRequest(contextSegments: ["登录验证码 483920"])
        XCTAssertTrue(CloudGatekeeper.sensitiveKinds(in: request).contains(.oneTimeCode))
    }

    func testPaymentCardInContextIsSensitive() {
        let request = screenRequest(contextSegments: ["4111 1111 1111 1111"])
        XCTAssertTrue(CloudGatekeeper.sensitiveKinds(in: request).contains(.paymentCard))
    }

    /// 普通手机号不是敏感内容：不得误拒正常输入。
    func testNormalPhoneNumberAndTextAreNotSensitive() {
        let request = screenRequest(contextSegments: ["我的手机号是 13800138000", "明天见"],
                                    candidates: ["你好", "尼好"])
        XCTAssertTrue(CloudGatekeeper.sensitiveKinds(in: request).isEmpty)
    }

    func testNormalPinyinOnlyRequestIsNotSensitive() {
        XCTAssertTrue(CloudGatekeeper.sensitiveKinds(in: screenRequest()).isEmpty)
    }
}
