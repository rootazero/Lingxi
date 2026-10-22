import Foundation
import RustHostBridge
import RustHostBridgeFFI
import XCTest

/// `lx_host_create_with_domain` 的 Swift 接线测试。
///
/// 关键判别：旧 `lx_host_create` **完全忽略**领域路径，所以「缺失的 domain.lx 让创建
/// 失败」只能由新符号产生——这正是接线是否生效的证据，无需依赖 38 MB 的真实
/// `domain.lx` 产物。
///
/// 词库用仓库内的 `core/assets/sample/sample.tsv`（原创样例，随源码提交），
/// 学习目录用本次新建的临时目录，不读用户配置/凭据。
final class HostDomainFFITests: XCTestCase {
    /// 空领域路径 ⇒ 旧入口（ABI v1–v3 行为不变）。
    func testEmptyDomainPathUsesLegacyCreate() throws {
        let dictPath = try Self.sampleDictionaryPath()
        let backend = try RustFFIBackend(config: HostConfig(
            dictPath: dictPath,
            learnDir: "",
            pageSize: 45,
            scheme: HostConfig.schemeQuanpin
        ))
        defer { backend.destroy() }

        let frame = try backend.process(.char(0x6E, nowMs: 1))  // "n"
        XCTAssertFalse(frame.markedText.isEmpty, "空领域路径仍应正常进入合成")
    }

    /// 非空但缺失的领域路径 ⇒ `NOT_FOUND`（stage = dict），且句柄不落地。
    func testMissingDomainFileFailsWithNotFound() throws {
        let dictPath = try Self.sampleDictionaryPath()
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("lingxi-absent-domain-\(UUID().uuidString).lx")

        XCTAssertThrowsError(try RustFFIBackend(config: HostConfig(
            dictPath: dictPath,
            learnDir: "",
            pageSize: 45,
            scheme: HostConfig.schemeQuanpin,
            domainPath: missing.path
        ))) { error in
            guard let bridgeError = error as? BridgeError else {
                return XCTFail("期望 BridgeError，实际: \(error)")
            }
            XCTAssertEqual(bridgeError.status, BridgeStatus.notFound)
            XCTAssertEqual(bridgeError.stage, BridgeStage.dict)
        }
    }

    /// 非绝对路径 ⇒ Rust 侧 `INVALID_ARGUMENT`（映射为 config stage）。
    func testRelativeDomainPathFailsWithInvalidArgument() throws {
        let dictPath = try Self.sampleDictionaryPath()

        XCTAssertThrowsError(try RustFFIBackend(config: HostConfig(
            dictPath: dictPath,
            learnDir: "",
            pageSize: 45,
            scheme: HostConfig.schemeQuanpin,
            domainPath: "relative/domain.lx"
        ))) { error in
            guard let bridgeError = error as? BridgeError else {
                return XCTFail("期望 BridgeError，实际: \(error)")
            }
            XCTAssertEqual(bridgeError.status, BridgeStatus.invalidArgument)
            XCTAssertEqual(bridgeError.stage, BridgeStage.config)
        }
    }

    /// 真实 `domain.lx`（构建产物，不随源码提交）在场时验证领域词确实进入候选。
    func testRealDomainDictionaryContributesCandidates() throws {
        let root = Self.repositoryRoot()
        let domain = root.appendingPathComponent("core/data/out/domain.lx")
        guard FileManager.default.isReadableFile(atPath: domain.path) else {
            throw XCTSkip("缺少 core/data/out/domain.lx（先构建领域产物）")
        }
        let dictPath = try Self.sampleDictionaryPath()

        let backend = try RustFFIBackend(config: HostConfig(
            dictPath: dictPath,
            learnDir: "",
            pageSize: 45,
            scheme: HostConfig.schemeQuanpin,
            domainPath: domain.path
        ))
        defer { backend.destroy() }

        var frame: FrameSnapshot?
        for byte in Array("yuanhaiziping".utf8) {
            frame = try backend.process(.char(byte, nowMs: 1))
        }
        let texts = frame?.candidates.map(\.text) ?? []
        XCTAssertTrue(texts.contains("渊海子平"), "领域词应出现在候选里: \(texts)")
    }

    // MARK: - fixtures

    private static func repositoryRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../../../")
            .standardizedFileURL
    }

    private static func sampleDictionaryPath() throws -> String {
        let sample = repositoryRoot().appendingPathComponent("core/assets/sample/sample.tsv")
        guard FileManager.default.isReadableFile(atPath: sample.path) else {
            throw XCTSkip("缺少 core/assets/sample/sample.tsv")
        }
        return sample.path
    }
}
