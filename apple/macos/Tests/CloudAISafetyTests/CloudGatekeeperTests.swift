import AIHostBridge
import CloudAI
import Foundation
import HostSupport
import XCTest

/// 旧 cloud 三字段事实不是新 cloud 同意；实际 URLSession 发送/取消见 CloudL2EnvelopeTests。
@MainActor
final class CloudGatekeeperTests: XCTestCase {
    private func facts() -> CloudFacts {
        CloudFacts(aiMasterEnabled: true, l2Enabled: true, provider: .cloud,
            l2AssociationEnabled: true, l2ReplacementSlots: 2,
            l3AutoSentenceCorrection: true, l3AutoConsent: nil, secureInputActive: false)
    }

    func testDefaultStateAndCloudMode() {
        let gate = CloudGatekeeper()
        XCTAssertFalse(gate.isAdmissible())
        gate.update(facts: CloudFacts(aiEnabled: true, secureInputActive: false, mode: .cloud), configuration: nil)
        XCTAssertTrue(gate.isAdmissible(), "统一 cloud 模式由显式的 L2 与安全闸控制")
    }

    func testExplicitNewPolicyAndEveryIndependentGate() {
        let gate = CloudGatekeeper()
        let enabled = facts()
        gate.update(facts: enabled, configuration: nil)
        XCTAssertTrue(gate.l2Admissible(providerOverride: .cloud, requireAssociation: true))
        var secure = enabled; secure.secureInputActive = true
        var masterOff = enabled; masterOff.aiMasterEnabled = false
        var l2Off = enabled; l2Off.l2Enabled = false
        var local = enabled; local.provider = .local
        for f in [secure, masterOff, l2Off, local] {
            gate.update(facts: f, configuration: nil)
            XCTAssertFalse(gate.isAdmissible())
        }
    }

    func testProviderAndAssociationGatesDoNotGrantL3() {
        let gate = CloudGatekeeper()
        var f = facts(); f.l2AssociationEnabled = false
        gate.update(facts: f, configuration: nil)
        XCTAssertTrue(gate.l2Admissible(requireAssociation: false))
        XCTAssertFalse(gate.l2Admissible(requireAssociation: true))
        XCTAssertTrue(gate.l2Admissible(providerOverride: .cloud))
        XCTAssertFalse(gate.l3Admissible(platformAllowsL3: true))
        XCTAssertFalse(gate.l3Admissible(platformAllowsL3: false))
    }

    func testL3AdmissibleIndependentOfL2Enabled() {
        let gate = CloudGatekeeper()
        var f = facts()
        f.provider = .cloud
        f.l3AutoConsent = L3AutoConsent(origin: "https://api.deepseek.com", policyRevision: 1,
                                        fieldScope: CloudGatekeeper.cloudL3Scope, granted: true)
        f.l2Enabled = false
        gate.update(facts: f, configuration: nil)
        XCTAssertTrue(gate.l3Admissible(platformAllowsL3: true), "L2 可关闭但已授权 L3 仍可独立运行")
        XCTAssertFalse(gate.l2Admissible(), "L2 上行仍受 l2Enabled 闸")
    }

    func testInvalidateDoesNotInventOrEraseConsent() {
        let gate = CloudGatekeeper()
        gate.update(facts: facts(), configuration: nil)
        gate.invalidateAll()
        XCTAssertTrue(gate.isAdmissible(), "物理取消与授权记录是不同事实")
        gate.update(facts: CloudFacts(aiEnabled: false, secureInputActive: false, mode: .local), configuration: nil)
        XCTAssertFalse(gate.isAdmissible())
    }
}
