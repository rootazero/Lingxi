import AIHostBridge
import CloudAI
import Foundation
import HostSupport
import XCTest

/// 旧 cloud 三字段事实不是新 BYOK 同意；实际 URLSession 发送/取消见 DedicatedL2Tests。
@MainActor
final class CloudL2GatekeeperTests: XCTestCase {
    private func facts() -> CloudL2Facts {
        CloudL2Facts(aiMasterEnabled: true, l2Enabled: true, l2Provider: .byok,
            l2AssociationEnabled: true, l2ReplacementSlots: 2, l3Provider: .followsL2,
            l3AutoSentenceCorrection: true, l3AutoConsent: nil,
            byokReauthRequired: false, secureInputActive: false)
    }

    func testDefaultStateAndLegacyCloudAreClosed() {
        let gate = CloudL2Gatekeeper()
        XCTAssertFalse(gate.isAdmissible())
        gate.update(facts: CloudL2Facts(aiEnabled: true, secureInputActive: false, mode: .cloud), configuration: nil)
        XCTAssertFalse(gate.isAdmissible(), "旧 cloud 需要重新授权，不继承旧三字段放行")
    }

    func testExplicitNewPolicyAndEveryIndependentGate() {
        let gate = CloudL2Gatekeeper()
        let enabled = facts()
        gate.update(facts: enabled, configuration: nil)
        XCTAssertTrue(gate.l2Admissible(providerOverride: .byok, requireAssociation: true))
        var secure = enabled; secure.secureInputActive = true
        var masterOff = enabled; masterOff.aiMasterEnabled = false
        var l2Off = enabled; l2Off.l2Enabled = false
        var local = enabled; local.l2Provider = .local
        var reauth = enabled; reauth.byokReauthRequired = true
        for f in [secure, masterOff, l2Off, local, reauth] {
            gate.update(facts: f, configuration: nil)
            XCTAssertFalse(gate.isAdmissible())
        }
    }

    func testProviderAndAssociationGatesDoNotGrantL3() {
        let gate = CloudL2Gatekeeper()
        var f = facts(); f.l2AssociationEnabled = false
        gate.update(facts: f, configuration: nil)
        XCTAssertTrue(gate.l2Admissible(requireAssociation: false))
        XCTAssertFalse(gate.l2Admissible(requireAssociation: true))
        XCTAssertFalse(gate.l2Admissible(providerOverride: .officialCloud))
        XCTAssertFalse(gate.l3Admissible(platformAllowsL3: true))
        XCTAssertFalse(gate.l3Admissible(platformAllowsL3: false))
    }

    func testL3AdmissibleIndependentOfL2Enabled() {
        let gate = CloudL2Gatekeeper()
        var f = facts()
        f.l3Provider = .byok
        f.l3AutoConsent = L3AutoConsent(origin: "https://api.deepseek.com", policyRevision: 1,
                                        fieldScope: CloudL2Gatekeeper.byokL3Scope, granted: true)
        f.l2Enabled = false
        gate.update(facts: f, configuration: nil)
        XCTAssertTrue(gate.l3Admissible(platformAllowsL3: true), "L2 可关闭但已授权 L3 仍可独立运行")
        XCTAssertFalse(gate.l2Admissible(), "L2 上行仍受 l2Enabled 闸")
    }

    func testInvalidateDoesNotInventOrEraseConsent() {
        let gate = CloudL2Gatekeeper()
        gate.update(facts: facts(), configuration: nil)
        gate.invalidateAll()
        XCTAssertTrue(gate.isAdmissible(), "物理取消与授权记录是不同事实")
        gate.update(facts: CloudL2Facts(aiEnabled: false, secureInputActive: false, mode: .local), configuration: nil)
        XCTAssertFalse(gate.isAdmissible())
    }
}
