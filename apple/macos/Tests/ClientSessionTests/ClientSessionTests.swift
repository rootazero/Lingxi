import ClientSession
import InputMethodKit
import XCTest

/// `ClientSession` 生命周期状态机测试（spec §5）。
///
/// 「停用不隐式提交」通过 ``MockTextInput/insertedTexts`` 证明：`deactivate`
/// 只更新宿主镜像，绝不调用 `insertText`。
final class ClientSessionTests: XCTestCase {

    private func makeSession(sessionId: UInt64 = 1) -> (ClientSession, MockTextInput) {
        let client = MockTextInput()
        let session = ClientSession(client: client, sessionId: sessionId)
        return (session, client)
    }

    func testInitialStateIsInactive() {
        let (session, _) = makeSession()
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(session.generation, 0)
        XCTAssertEqual(session.markedTextRange, NSRange(location: 0, length: 0))
        XCTAssertFalse(session.hasComposition)
    }

    func testActivateEnablesSessionAndAllocatesGeneration() {
        let (session, client) = makeSession()
        session.activate(client: client)
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(session.generation, 1)
        XCTAssertTrue(session.client === client)
    }

    func testGenerationIncrementsOnEveryActivate() {
        let (session, client) = makeSession()
        session.activate(client: client)
        let first = session.generation
        session.deactivate()
        session.activate(client: client)
        let second = session.generation
        session.deactivate()
        session.activate(client: client)
        XCTAssertEqual(first, 1)
        XCTAssertEqual(second, 2)
        XCTAssertEqual(session.generation, 3)
        XCTAssertGreaterThan(session.generation, second)
    }

    func testActivateResetsResidualMarkedRange() {
        let (session, client) = makeSession()
        session.activate(client: client)
        session.updateMarkedRange(NSRange(location: 3, length: 4))
        XCTAssertTrue(session.hasComposition)

        session.activate(client: client)
        XCTAssertEqual(session.markedTextRange, NSRange(location: 0, length: 0))
        XCTAssertFalse(session.hasComposition)
    }

    func testDeactivateClearsActiveAndMarkedRange() {
        let (session, client) = makeSession()
        session.activate(client: client)
        session.updateMarkedRange(NSRange(location: 0, length: 2))

        session.deactivate()
        XCTAssertFalse(session.isActive)
        XCTAssertEqual(session.markedTextRange, NSRange(location: 0, length: 0))
        XCTAssertFalse(session.hasComposition)
    }

    /// §5 规则 4：停用**不得隐式上屏**。
    ///
    /// 即使存在未提交的 marked text，`deactivate` 也不得把 pending preedit
    /// 当作 commit 写进目标应用——`MockTextInput` 记录的提交必须仍然为空。
    func testDeactivateDoesNotImplicitlyCommit() {
        let (session, client) = makeSession()
        session.activate(client: client)
        // 模拟一个未完成的组成：marked text 覆盖文档 0..2。
        session.updateMarkedRange(NSRange(location: 0, length: 2))
        XCTAssertTrue(session.hasComposition)

        session.deactivate()

        XCTAssertTrue(client.insertedTexts.isEmpty, "deactivate 不得隐式提交任何文本")
        XCTAssertTrue(client.markedWrites.isEmpty, "ClientSession 自身不写 marked text（由 InputController 驱动）")
    }

    func testUpdateMarkedRangeMirrorsCompositionFact() {
        let (session, client) = makeSession()
        session.activate(client: client)
        session.updateMarkedRange(NSRange(location: 5, length: 3))
        XCTAssertEqual(session.markedTextRange, NSRange(location: 5, length: 3))
        XCTAssertTrue(session.hasComposition)

        session.updateMarkedRange(NSRange(location: 0, length: 0))
        XCTAssertFalse(session.hasComposition)
    }

    func testSessionIdIsStableForLifecycle() {
        let (session, client) = makeSession(sessionId: 77)
        XCTAssertEqual(session.sessionId, 77)
        session.activate(client: client)
        session.deactivate()
        session.activate(client: client)
        XCTAssertEqual(session.sessionId, 77, "sessionId 在实例生命周期内不变")
    }

    /// 重复 activate（含不经 deactivate 的重入）都必须推进 activationToken，
    /// 且 deactivate 不改变它；`sessionId` 不随之变化。
    func testActivationTokenAdvancesOnEveryActivate() {
        let (session, client) = makeSession(sessionId: 9)
        XCTAssertEqual(session.activationToken, 0)
        session.activate(client: client)
        XCTAssertEqual(session.activationToken, 1)
        session.deactivate()
        XCTAssertEqual(session.activationToken, 1, "deactivate 不推进令牌")
        session.activate(client: client)
        XCTAssertEqual(session.activationToken, 2)
        session.activate(client: client)
        XCTAssertEqual(session.activationToken, 3, "重入 activate 同样推进令牌")
        XCTAssertEqual(session.sessionId, 9)
    }
}
