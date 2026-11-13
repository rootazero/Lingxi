import CandidatePanelController
import ClientSession
import CryptoKit
import Foundation
import HostSupport
import InputController
import KeyEventNormalizer
import RustHostBridge
import XCTest

/// T10：导航 bundle 身份与交付门禁。
///
/// 分两层：
/// 1. 接口兼容（包身份、必需模块、头文件符号、T7/T8/T9 接口）：直接读取提交树里的真实源码与头文件。
/// 2. 验证器 / 构建脚本行为：在临时目录里用 clang 生成**真实 Mach-O 夹具**（不是伪造 hash），
///    再驱动 `verify-navigation-bundle.sh` 与 `build-input-method.sh`，断言退出码与原因。
///    夹具不触及真实 `libffi.a`、seed 词库或任何已安装的输入法。
final class BundleCompatibilityTests: XCTestCase {
    // MARK: - 路径与进程辅助

    /// 仓库根：`apple/macos/Tests/NavigationTests/<file>` 向上五层。
    private static let repoRoot: URL = {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }()
    var repoRoot: URL { Self.repoRoot }
    var scriptsDir: URL { repoRoot.appendingPathComponent("apple/macos/Scripts") }
    private var verifier: URL { scriptsDir.appendingPathComponent("verify-navigation-bundle.sh") }
    private var buildScript: URL { scriptsDir.appendingPathComponent("build-input-method.sh") }
    private var headerURL: URL { repoRoot.appendingPathComponent("core/crates/ffi/include/lingxi_track_a.h") }
    private var aiHeaderURL: URL { repoRoot.appendingPathComponent("core/crates/ffi/include/lingxi_track_b_ai.h") }

    struct Run { let status: Int32; let output: String }

    @discardableResult
    func run(_ exe: String, _ args: [String], cwd: URL? = nil, env: [String: String] = [:]) throws -> Run {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = args
        if let cwd { process.currentDirectoryURL = cwd }
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in env { environment[key] = value }
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Run(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    func bash(_ script: URL, _ args: [String], cwd: URL? = nil, env: [String: String] = [:]) throws -> Run {
        try run("/bin/bash", [script.path] + args, cwd: cwd, env: env)
    }

    private func sha256(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
    }

    /// 去掉签名后的 SHA-256（与验证器同口径：`codesign --remove-signature` 副本）。
    private func unsignedSha256(_ url: URL) throws -> String {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("unsigned-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: url, to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        _ = try run("/usr/bin/codesign", ["--remove-signature", copy.path])
        return try sha256(copy)
    }

    /// 解析头文件里声明的全部 `lx_*` 导出函数名（与 Rust ABI 的唯一契约）。
    private func headerSymbols(at url: URL? = nil) throws -> [String] {
        let text = try String(contentsOf: url ?? headerURL, encoding: .utf8)
        let regex = try NSRegularExpression(pattern: #"^(?:LxStatus|void|[A-Za-z_][A-Za-z0-9_ \*]*?)\s+\**(lx_[a-z0-9_]+)\("#,
                                            options: [.anchorsMatchLines])
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    // MARK: - 夹具

    final class Fixture {
        let root: URL
        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("lingxi-t10-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: root) }
        func path(_ relative: String) -> URL { root.appendingPathComponent(relative) }
    }

    /// 以 clang 生成真实 arm64 目标：`names` 里的每个函数都是外部符号。
    private func compileObject(names: [String], into fixture: Fixture, label: String) throws -> URL {
        let source = fixture.path("\(label).c")
        let object = fixture.path("\(label).o")
        let body = names.map { "int \($0)(void) { return 0; }" }.joined(separator: "\n")
        try (body + "\n").write(to: source, atomically: true, encoding: .utf8)
        let result = try run("/usr/bin/clang", ["-arch", "arm64", "-c", source.path, "-o", object.path])
        XCTAssertEqual(result.status, 0, "clang 编译夹具失败: \(result.output)")
        return object
    }

    private func makeArchive(names: [String], into fixture: Fixture, at relative: String) throws -> URL {
        let object = try compileObject(names: names, into: fixture, label: "obj-" + URL(fileURLWithPath: relative).lastPathComponent)
        let archive = fixture.path(relative)
        try FileManager.default.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: archive)
        let result = try run("/usr/bin/ar", ["rcs", archive.path, object.path])
        XCTAssertEqual(result.status, 0, "ar 失败: \(result.output)")
        return archive
    }

    private func makeExecutable(names: [String], into fixture: Fixture, at relative: String) throws -> URL {
        let source = fixture.path("exe-\(UUID().uuidString).c")
        let body = names.map { "int \($0)(void) { return 0; }" }.joined(separator: "\n")
        try (body + "\nint main(void) { return 0; }\n").write(to: source, atomically: true, encoding: .utf8)
        let exe = fixture.path(relative)
        try FileManager.default.createDirectory(at: exe.deletingLastPathComponent(), withIntermediateDirectories: true)
        let result = try run("/usr/bin/clang", ["-arch", "arm64", source.path, "-o", exe.path])
        XCTAssertEqual(result.status, 0, "clang 链接夹具失败: \(result.output)")
        return exe
    }

    /// 在夹具里建一个只含头文件与 Package.swift 的最小 git 仓库并提交，返回仓库根。
    private func makeGitRepo(in fixture: Fixture) throws -> URL {
        let repo = fixture.path("repo")
        let headerDir = repo.appendingPathComponent("core/crates/ffi/include")
        try FileManager.default.createDirectory(at: headerDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: headerURL, to: headerDir.appendingPathComponent("lingxi_track_a.h"))
        let official = repo.appendingPathComponent("core/crates/engine/src/emoji/official.rs")
        try FileManager.default.createDirectory(at: official.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: repoRoot.appendingPathComponent("core/crates/engine/src/emoji/official.rs"), to: official)
        let macos = repo.appendingPathComponent("apple/macos")
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        try "// fixture package\n".write(to: macos.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        for args in [["init", "-q"], ["add", "-A"],
                     ["-c", "user.name=t10", "-c", "user.email=t10@example.invalid", "commit", "-q", "-m", "fixture"]] {
            let result = try run("/usr/bin/git", args, cwd: repo)
            XCTAssertEqual(result.status, 0, "git \(args) 失败: \(result.output)")
        }
        return repo
    }

    /// 伪英文词表（真实两列 TSV：`word<TAB>category,category`，无表头）。
    static let englishWordsFixture = "# lingxi-english-resource-v2 key display frequency_milli frequency_source provenance categories\napple\tapple\t-\trank-fallback\tesdb\tesdb-50\napplication\tapplication\t-\trank-fallback\tesdb,cspell-software-terms\tesdb-40,cspell-software-terms\napp\tapp\t-\trank-fallback\tesdb\tesdb-60\n"
    static let emojiAnnotationsFixture = "# lingxi-emoji-resource-v1 word emoji\nhaha\t😄\n"
    static let emojiSearchFixture = "# lingxi-emoji-search-resource-v1 id category zh en aliases text\n0001\temoji\t笑\tlaugh\txiao\t😂\n"
    static let emojiNoticeFixture = "UNICODE LICENSE V3\nUnicode CLDR release-47\n"
    static let levelsFixture = "A1\tapple\nA2\tanswer\nB1\tbenefit\nB2\tstatistics\nC1\tabstract\nC2\tphilosophy\n"
    static let levelsNoticeFixture = "CEFR-J Wordlist 1.5 attribution\nOctanove C1/C2 1.0, CC BY-SA 4.0\n"

    struct Bundle {
        let app: URL
        let manifest: URL
        let repo: URL
        let archive: URL
        let executable: URL
    }

    // MARK: - 合成辅助码资源（仅门禁夹具）

    /// 8105 个 CJK 统一汉字（U+4E00 起连续码位），笔画码统一为合成值 `h`。
    /// 这是构建/验证门禁的合成夹具，不是产品数据：不含 GF 0023-2020 或 CNS11643 的
    /// 真实笔画序列，不得复制进仓库的 `core/data/out`。
    static let syntheticAuxiliaryCharacterCount = 8105
    static let syntheticAuxiliaryFirstScalar: UInt32 = 0x4E00
    static let syntheticAuxiliaryCode = "h"

    /// 在目录内生成自洽的合成辅助码资源：表、带校验和/来源/计数的 manifest 与真实许可文本。
    private func writeSyntheticAuxiliaryResources(into directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var table = ""
        var provenance: [String: String] = [:]
        for offset in 0..<Self.syntheticAuxiliaryCharacterCount {
            let scalar = try XCTUnwrap(Unicode.Scalar(Self.syntheticAuxiliaryFirstScalar + UInt32(offset)),
                                       "合成辅助码夹具字符越界")
            let character = String(Character(scalar))
            table += "\(character)\t\(Self.syntheticAuxiliaryCode)\n"
            provenance[character] = "synthetic-packaging-only"
        }
        let tableURL = directory.appendingPathComponent("aux-strokes.tsv")
        try Data(table.utf8).write(to: tableURL)
        let manifest: [String: Any] = [
            "format": 1,
            "word_rule": "stroke",
            "synthetic_fixture": "仅用于构建/验证门禁测试；8105 个合成汉字码位与合成笔画码，不是产品数据",
            "counts": [
                "coded": provenance.count,
                "mainland": provenance.count,
                "required_mainland": Self.syntheticAuxiliaryCharacterCount,
                "missing_mainland": 0,
                "cns_supplement": 0,
                "ambiguous_cns_omitted": 0,
                "regional_overlap": 0,
                "regional_sequence_differences": 0,
                "regional_code_differences": 0,
            ],
            "regional_differences": [String: Any](),
            "characters": provenance,
            "table_sha256": try sha256(tableURL),
        ]
        let manifestData = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
        try manifestData.write(to: directory.appendingPathComponent("aux-strokes-manifest.json"))
        for name in ["NOTICE-auxiliary.txt", "LICENSE-OFL-1.1.txt"] {
            try Data("Original synthetic packaging fixture; not official stroke data.\n".utf8)
                .write(to: directory.appendingPathComponent(name))
        }
    }

    /// Test-local verifier dependency injection; production scripts have no synthetic bypass.
    func fixtureVerifier(repo: URL) throws -> URL {
        let directory = repo.deletingLastPathComponent().appendingPathComponent("auxiliary-orchestration")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let target = directory.appendingPathComponent("verify-navigation-bundle.sh")
        let double = repoRoot.appendingPathComponent("apple/macos/Tests/Fixtures/verify-synthetic-auxiliary.py")
        var script = try String(contentsOf: verifier, encoding: .utf8)
        script = script.replacingOccurrences(of: "SCRIPT_DIR=\"$(cd \"$(dirname \"${BASH_SOURCE[0]}\")\" && pwd)\"",
                                              with: "SCRIPT_DIR=\"\(scriptsDir.path)\"")
        script = script.replacingOccurrences(of: "AUXILIARY_VALIDATOR=\"${DEFAULT_REPO_ROOT}/core/tools/auxiliary/verify_strokes.py\"",
                                              with: "AUXILIARY_VALIDATOR=\"\(double.path)\"")
        try script.write(to: target, atomically: true, encoding: .utf8)
        return target
    }

    /// 生成一个自洽 bundle：真实 Mach-O 可执行文件 + 完整符号归档 + `--emit-manifest` 产出的 manifest。
    func makeMatchedBundle(_ fixture: Fixture) throws -> Bundle {
        let symbols = try headerSymbols()
        XCTAssertFalse(symbols.isEmpty, "头文件没有解析出任何 lx_* 符号")
        let repo = try makeGitRepo(in: fixture)
        let archive = try makeArchive(names: symbols, into: fixture, at: "target/libffi.a")
        let app = fixture.path("dist/Lingxi.app")
        let contents = app.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let exe = try makeExecutable(names: symbols, into: fixture, at: "dist/Lingxi.app/Contents/MacOS/LingxiHost")
        try Data("fixture-seed\n".utf8).write(to: resources.appendingPathComponent("seed.lx"))
        try Data("fixture-notice\n".utf8).write(to: resources.appendingPathComponent("NOTICE-seed.txt"))
        try Data(Self.emojiSearchFixture.utf8).write(to: resources.appendingPathComponent("emoji-search.tsv"))
        try Data(Self.englishWordsFixture.utf8).write(to: resources.appendingPathComponent("english-words.tsv"))
        try Data(Self.emojiAnnotationsFixture.utf8).write(to: resources.appendingPathComponent("emoji-annotations.tsv"))
        try Data(Self.emojiNoticeFixture.utf8).write(to: resources.appendingPathComponent("NOTICE-emoji.txt"))
        try copyLevelResources(to: resources)
        try writeSyntheticAuxiliaryResources(into: resources)
        try copyRuntimeNotices(to: resources)
        try copyBundleIcons(to: resources)
        try FileManager.default.copyItem(
            at: repoRoot.appendingPathComponent("apple/macos/Sources/MacInputMethodApp/Info.plist"),
            to: contents.appendingPathComponent("Info.plist"))
        try Data("APPL????".utf8).write(to: contents.appendingPathComponent("PkgInfo"))
        let manifest = resources.appendingPathComponent("navigation-build.json")
        let emit = try bash(try fixtureVerifier(repo: repo), ["--emit-manifest", "--bundle", app.path, "--manifest", manifest.path,
                                       "--repo-root", repo.path, "--archive", archive.path,
                                       "--header", repo.appendingPathComponent("core/crates/ffi/include/lingxi_track_a.h").path,
                                       "--configuration", "fixture"])
        XCTAssertEqual(emit.status, 0, "夹具 manifest 生成失败: \(emit.output)")
        return Bundle(app: app, manifest: manifest, repo: repo, archive: archive, executable: exe)
    }

    /// 两类 bundle 夹具均使用构建脚本的真实资源，manifest hash 校验保持开启。
    private func copyLevelResources(to resources: URL) throws {
        try Data(Self.levelsFixture.utf8).write(to: resources.appendingPathComponent("levels-en.tsv"))
        try Data(Self.levelsNoticeFixture.utf8).write(to: resources.appendingPathComponent("NOTICE-levels-en.txt"))
    }

    private func copyRuntimeNotices(to resources: URL) throws {
        let result = try run("/usr/bin/env", ["python3", "-I", scriptsDir.appendingPathComponent("prepare-local-context-model.py").path,
                                               "--copy-runtime-notices", resources.appendingPathComponent("LocalContextModel").path])
        XCTAssertEqual(result.status, 0, "ORT notice fixture copy failed: \(result.output)")
    }

    private func copyBundleIcons(to resources: URL) throws {
        let source = repoRoot.appendingPathComponent("apple/macos/Sources/MacInputMethodApp/Resources")
        for icon in ["AppIcon.icns", "MenuBarIcon.tiff"] {
            try FileManager.default.copyItem(at: source.appendingPathComponent(icon),
                                            to: resources.appendingPathComponent(icon))
        }
    }

    func verify(_ bundle: Bundle, extra: [String] = []) throws -> Run {
        try bash(try fixtureVerifier(repo: bundle.repo), ["--bundle", bundle.app.path, "--manifest", bundle.manifest.path,
                            "--repo-root", bundle.repo.path, "--archive", bundle.archive.path] + extra)
    }

    private func mutateManifest(_ bundle: Bundle, _ change: (inout [String: Any]) -> Void) throws {
        let data = try Data(contentsOf: bundle.manifest)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        change(&object)
        let out = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
        try out.write(to: bundle.manifest)
    }

    // MARK: - 接口兼容（提交树事实）

    func testPackageIdentityMatchesBundleContract() throws {
        let package = try String(contentsOf: repoRoot.appendingPathComponent("apple/macos/Package.swift"), encoding: .utf8)
        XCTAssertTrue(package.contains("name: \"LingxiHost\""), "Package 名应为 LingxiHost")
        XCTAssertTrue(package.contains(".executable(name: \"LingxiHost\", targets: [\"MacInputMethodApp\"])"),
                      "产品应为 executable LingxiHost -> MacInputMethodApp")
        XCTAssertTrue(package.contains("../../core/target/release/libffi.a"), "必须以 archive 全路径链接 release libffi.a，不走 dlsym")
        for module in ["HostSupport", "KeyEventNormalizer", "ClientSession", "RustHostBridge", "RustHostBridgeFFI",
                       "CLingxiTrackA", "CandidatePanelController", "InputController", "InputMethodServer",
                       "NavigationTests", "NavigationPerformanceTests"] {
            XCTAssertTrue(package.contains("\"\(module)\""), "Package.swift 缺少必需模块 \(module)")
        }
        let plistData = try Data(contentsOf: repoRoot.appendingPathComponent("apple/macos/Sources/MacInputMethodApp/Info.plist"))
        let plist = try XCTUnwrap(PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any])
        XCTAssertEqual(plist["CFBundleExecutable"] as? String, "LingxiHost")
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, "com.lingxi.inputmethod.TrackA")
    }

    func testHeaderDeclaresNavigationSymbolsAndSwiftUsesOnlyHeaderSymbols() throws {
        let trackA = Set(try headerSymbols())
        // CLingxiTrackA module map 同时导出 Track B/C AI 头（契约 §11.2）；Swift 用到的符号必须在二者之一声明。
        let declared = trackA.union(try headerSymbols(at: aiHeaderURL))
        for required in ["lx_host_create", "lx_host_process", "lx_host_query_slice", "lx_host_set_view",
                         "lx_host_persist", "lx_host_maintain", "lx_host_destroy"] {
            XCTAssertTrue(trackA.contains(required), "ABI 头文件缺少 \(required)（T7 导航契约）")
        }
        let backend = try String(contentsOf: repoRoot.appendingPathComponent("apple/macos/Sources/RustHostBridgeFFI/RustFFIBackend.swift"),
                                 encoding: .utf8)
        let regex = try NSRegularExpression(pattern: #"\b(lx_host_[a-z0-9_]+)\("#)
        let used = Set(regex.matches(in: backend, range: NSRange(backend.startIndex..., in: backend)).compactMap {
            Range($0.range(at: 1), in: backend).map { String(backend[$0]) }
        })
        XCTAssertTrue(used.contains("lx_host_query_slice") && used.contains("lx_host_set_view"), "Swift 后端必须调用切片与视图入口")
        XCTAssertTrue(used.isSubset(of: declared), "Swift 调用了头文件未声明的符号: \(used.subtracting(declared))")
    }

    func testNoDynamicSymbolFallbackInHostSources() throws {
        let sources = repoRoot.appendingPathComponent("apple/macos/Sources")
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var offenders: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" || url.pathExtension == "c" {
            let text = try String(contentsOf: url, encoding: .utf8)
            // 注释里允许出现 dlsym 字样；检查调用形态。
            if text.contains("dlsym(") || text.contains("dlopen(") { offenders.append(url.lastPathComponent) }
        }
        XCTAssertEqual(offenders, [], "宿主源码不得 dlsym/dlopen 兜底缺失的 Rust 符号: \(offenders)")
    }

    /// T7/T8/T9 公开接口在编译期固定：任一签名漂移这里直接编译失败。
    func testNavigationInterfacesRemainCompatible() throws {
        // T7：HostBackend 切片 / 视图入口签名。
        let querySlice: (HostBackend) -> (UInt64, UInt32, UInt32) throws -> CandidateSliceSnapshot = { $0.querySlice }
        let setView: (HostBackend) -> (UInt64, UInt32, UInt32) throws -> FrameSnapshot = { $0.setView }
        _ = (querySlice, setView)
        // T8：协调器与 payload 类型存在，字段可读。
        _ = CandidateNavigationCoordinator.self
        _ = VisibleCandidateSnapshot.self
        _ = KeyEventNormalizer.self
        // T9：会话与 payload 身份（activationToken 由 ClientSession 持有）。
        _ = ClientSession.self
        let payloadType: Any.Type = CandidateSelectionPayload.self
        XCTAssertNotNil(payloadType)
        // T7 快照字段（total / hasMore / actualStart）。
        let slice = CandidateSliceSnapshot(generation: 1, sessionId: 0, total: 3, actualStart: 0, items: [], hasMore: false)
        XCTAssertEqual(slice.total, 3)
        XCTAssertFalse(slice.hasMore)
    }

    // MARK: - 验证器：通过 / 失败 / 阻塞

    func testMatchedBundlePassesWithExitZero() throws {
        let fixture = try Fixture()
        let bundle = try makeMatchedBundle(fixture)
        let result = try verify(bundle)
        XCTAssertEqual(result.status, 0, "自洽 bundle 应通过验证: \(result.output)")
        XCTAssertTrue(result.output.contains("PASS"), result.output)
    }

    func testManifestRecordsIndependentlyComputedHashesAndSeparatesFactKinds() throws {
        let fixture = try Fixture()
        let bundle = try makeMatchedBundle(fixture)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: bundle.manifest)) as? [String: Any])
        let generated = try XCTUnwrap(object["generated"] as? [String: Any])
        // 可执行文件 hash 取去签名后的字节（codesign 会改写 Mach-O，manifest 在签名前写入）。
        XCTAssertEqual(generated["executableUnsignedSha256"] as? String, try unsignedSha256(bundle.executable))
        XCTAssertEqual(generated["ffiArchiveSha256"] as? String, try sha256(bundle.archive))
        XCTAssertEqual(generated["seedSha256"] as? String,
                       try sha256(bundle.app.appendingPathComponent("Contents/Resources/seed.lx")))
        XCTAssertEqual(generated["noticeSha256"] as? String,
                       try sha256(bundle.app.appendingPathComponent("Contents/Resources/NOTICE-seed.txt")))
        XCTAssertEqual(generated["englishWordsSha256"] as? String,
                       try sha256(bundle.app.appendingPathComponent("Contents/Resources/english-words.tsv")))
        XCTAssertEqual(generated["emojiAnnotationsSha256"] as? String,
                       try sha256(bundle.app.appendingPathComponent("Contents/Resources/emoji-annotations.tsv")))
        XCTAssertEqual(generated["emojiNoticeSha256"] as? String,
                       try sha256(bundle.app.appendingPathComponent("Contents/Resources/NOTICE-emoji.txt")))
        XCTAssertEqual(generated["levelsSha256"] as? String,
                       try sha256(bundle.app.appendingPathComponent("Contents/Resources/levels-en.tsv")))
        XCTAssertEqual(generated["levelsNoticeSha256"] as? String,
                       try sha256(bundle.app.appendingPathComponent("Contents/Resources/NOTICE-levels-en.txt")))
        for (icon, key) in [("AppIcon.icns", "appIconSha256"), ("MenuBarIcon.tiff", "menuBarIconSha256")] {
            let resource = bundle.app.appendingPathComponent("Contents/Resources/\(icon)")
            let source = repoRoot.appendingPathComponent("apple/macos/Sources/MacInputMethodApp/Resources/\(icon)")
            XCTAssertEqual(try Data(contentsOf: resource), try Data(contentsOf: source))
            XCTAssertEqual(generated[key] as? String, try sha256(resource))
        }
        let committed = try XCTUnwrap(object["committedTree"] as? [String: Any])
        XCTAssertEqual(committed["ffiHeaderSha256"] as? String,
                       try sha256(bundle.repo.appendingPathComponent("core/crates/ffi/include/lingxi_track_a.h")))
        XCTAssertEqual((committed["commit"] as? String)?.count, 40)
        XCTAssertEqual((committed["tree"] as? String)?.count, 40)
        // 三类事实分开：提交树 / 生成物 / 不属于代码资源的本地报告。
        let reports = try XCTUnwrap(object["nonCodeArtifacts"] as? [String: Any])
        XCTAssertNotNil(reports["excludedFromBundle"])
        XCTAssertNotNil(object["producer"] as? [String: Any])
        // manifest 不得携带用户路径。
        let text = try String(contentsOf: bundle.manifest, encoding: .utf8)
        XCTAssertFalse(text.contains("/Users/"), "manifest 含用户路径")
        XCTAssertFalse(text.contains(NSHomeDirectory()), "manifest 含 HOME 路径")
    }

    func testVerifierRejectsMissingEmptyOrTamperedEmojiResources() throws {
        for (name, label) in [("emoji-annotations.tsv", "emoji-annotations.tsv"), ("emoji-search.tsv", "emoji-search.tsv"), ("NOTICE-emoji.txt", "NOTICE-emoji.txt")] {
            for mutation in ["missing", "empty", "tampered"] {
                let fixture = try Fixture()
                let bundle = try makeMatchedBundle(fixture)
                let resource = bundle.app.appendingPathComponent("Contents/Resources/\(name)")
                let original = try Data(contentsOf: resource)
                switch mutation {
                case "missing": try FileManager.default.removeItem(at: resource)
                case "empty": try Data().write(to: resource)
                default: try Data(original + Data("changed\n".utf8)).write(to: resource)
                }
                let result = try verify(bundle)
                XCTAssertNotEqual(result.status, 0, "\(name) \(mutation) 必须拒绝")
                XCTAssertTrue(result.output.contains(label) || result.output.contains(label.split(separator: ".", maxSplits: 1).first.map(String.init) ?? label), result.output)
            }
        }
    }

    func testVerifierRejectsMissingOrTamperedIcons() throws {
        for (icon, label) in [("AppIcon.icns", "AppIcon"), ("MenuBarIcon.tiff", "MenuBarIcon")] {
            for missing in [true, false] {
                let fixture = try Fixture()
                let bundle = try makeMatchedBundle(fixture)
                let resource = bundle.app.appendingPathComponent("Contents/Resources/\(icon)")
                if missing {
                    try FileManager.default.removeItem(at: resource)
                } else {
                    try Data("tampered-icon\n".utf8).write(to: resource)
                }
                let result = try verify(bundle)
                XCTAssertNotEqual(result.status, 0, "\(icon) 缺失/篡改必须拒绝")
                XCTAssertTrue(result.output.contains(label), result.output)
            }
        }
    }

    func testManifestRejectsMismatchedHeaderOrExecutable() throws {
        // 头文件 hash 被改。
        do {
            let fixture = try Fixture()
            let bundle = try makeMatchedBundle(fixture)
            try mutateManifest(bundle) { object in
                var committed = object["committedTree"] as? [String: Any] ?? [:]
                committed["ffiHeaderSha256"] = String(repeating: "0", count: 64)
                object["committedTree"] = committed
            }
            let result = try verify(bundle)
            XCTAssertNotEqual(result.status, 0, "header hash 被改必须非零退出")
            XCTAssertTrue(result.output.contains("header"), "失败原因应指明 header: \(result.output)")
        }
        // 可执行文件被替换。
        do {
            let fixture = try Fixture()
            let bundle = try makeMatchedBundle(fixture)
            _ = try makeExecutable(names: try headerSymbols() + ["extra_marker"], into: fixture,
                                   at: "dist/Lingxi.app/Contents/MacOS/LingxiHost")
            let result = try verify(bundle)
            XCTAssertNotEqual(result.status, 0, "可执行文件与 manifest 不一致必须非零退出")
            XCTAssertTrue(result.output.contains("executable"), "失败原因应指明 executable: \(result.output)")
        }
        // manifest 里的可执行 hash 被改。
        do {
            let fixture = try Fixture()
            let bundle = try makeMatchedBundle(fixture)
            try mutateManifest(bundle) { object in
                var generated = object["generated"] as? [String: Any] ?? [:]
                generated["executableUnsignedSha256"] = String(repeating: "f", count: 64)
                object["generated"] = generated
            }
            let result = try verify(bundle)
            XCTAssertNotEqual(result.status, 0)
            XCTAssertTrue(result.output.contains("executable"), result.output)
        }
    }

    func testVerifierRejectsCommitOrTreeThatDoesNotMatchRepository() throws {
        let fixture = try Fixture()
        let bundle = try makeMatchedBundle(fixture)
        try mutateManifest(bundle) { object in
            var committed = object["committedTree"] as? [String: Any] ?? [:]
            committed["tree"] = String(repeating: "a", count: 40)
            object["committedTree"] = committed
        }
        let result = try verify(bundle)
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("tree"), result.output)
    }

    func testVerifierRejectsDirtyBuildUnlessExplicitlyAllowed() throws {
        let fixture = try Fixture()
        let bundle = try makeMatchedBundle(fixture)
        try mutateManifest(bundle) { object in
            var committed = object["committedTree"] as? [String: Any] ?? [:]
            committed["dirty"] = true
            object["committedTree"] = committed
        }
        let strict = try verify(bundle)
        XCTAssertNotEqual(strict.status, 0, "dirty 构建默认不得通过")
        XCTAssertTrue(strict.output.contains("dirty"), strict.output)
        let allowed = try verify(bundle, extra: ["--allow-dirty"])
        XCTAssertEqual(allowed.status, 0, "显式 --allow-dirty 时应只给出警告: \(allowed.output)")
    }

    func testVerifierRejectsSeedTamperingAndPerfArtifactsInsideBundle() throws {
        do {
            let fixture = try Fixture()
            let bundle = try makeMatchedBundle(fixture)
            try Data("tampered\n".utf8).write(to: bundle.app.appendingPathComponent("Contents/Resources/seed.lx"))
            let result = try verify(bundle)
            XCTAssertNotEqual(result.status, 0)
            XCTAssertTrue(result.output.contains("seed"), result.output)
        }
        for stray in ["baseline.json", "after.json", "rust.json", "capture.png"] {
            let fixture = try Fixture()
            let bundle = try makeMatchedBundle(fixture)
            try Data("{}".utf8).write(to: bundle.app.appendingPathComponent("Contents/Resources/\(stray)"))
            let result = try verify(bundle)
            XCTAssertNotEqual(result.status, 0, "\(stray) 不是代码资源，不得出现在 bundle 里")
            XCTAssertTrue(result.output.contains(stray), result.output)
        }
    }

    func testVerifierRejectsExecutableMissingRequiredSymbolAndStaleArchive() throws {
        do {
            let fixture = try Fixture()
            let bundle = try makeMatchedBundle(fixture)
            let symbols = try headerSymbols().filter { $0 != "lx_host_query_slice" && $0 != "lx_host_set_view" }
            _ = try makeExecutable(names: symbols, into: fixture, at: "dist/Lingxi.app/Contents/MacOS/LingxiHost")
            // 让 manifest 与新可执行文件一致，隔离出「缺符号」这一原因。
            let hash = try unsignedSha256(bundle.executable)
            try mutateManifest(bundle) { object in
                var generated = object["generated"] as? [String: Any] ?? [:]
                generated["executableUnsignedSha256"] = hash
                object["generated"] = generated
            }
            let result = try verify(bundle)
            XCTAssertNotEqual(result.status, 0)
            XCTAssertTrue(result.output.contains("lx_host_query_slice"), "应点名缺失符号: \(result.output)")
        }
        do {
            let fixture = try Fixture()
            let bundle = try makeMatchedBundle(fixture)
            let old = try headerSymbols().filter { $0 != "lx_host_query_slice" && $0 != "lx_host_set_view" }
            _ = try makeArchive(names: old, into: fixture, at: "target/libffi.a")
            let result = try verify(bundle)
            XCTAssertNotEqual(result.status, 0, "archive 与 manifest/头文件不一致必须失败")
            XCTAssertTrue(result.output.contains("archive"), result.output)
        }
    }

    func testVerifierReportsBlockedWhenBundleOrManifestIsAbsent() throws {
        let fixture = try Fixture()
        let missing = try bash(verifier, ["--bundle", fixture.path("nope/Lingxi.app").path,
                                          "--manifest", fixture.path("nope/navigation-build.json").path])
        XCTAssertEqual(missing.status, 3, "缺 bundle 是资源阻塞（退出 3），不是代码失败: \(missing.output)")
        XCTAssertTrue(missing.output.contains("BLOCKED"), missing.output)
        let usage = try bash(verifier, ["--bundle", fixture.path("x").path])
        XCTAssertEqual(usage.status, 2, "缺少 --manifest 是用法错误（退出 2）: \(usage.output)")
    }

    // MARK: - 构建脚本：替换前校验

    /// 在临时目录复制脚本并布置最小「仓库」：头文件、Info.plist、seed、给定的 libffi.a。
    /// 同步 git init：门禁 d) 需仓库 commit / tree 才能验证 manifest receipt。
    private func makeFakeBuildTree(_ fixture: Fixture, archiveNames: [String]) throws -> (script: URL, installRoot: URL, archive: URL) {
        let tree = fixture.path("tree")
        let macos = tree.appendingPathComponent("apple/macos")
        let sharedScripts = tree.appendingPathComponent("apple/Scripts")
        try FileManager.default.createDirectory(at: sharedScripts, withIntermediateDirectories: true)
        for name in ["cargo-guarded.sh", "cargo-memory-guard.sh"] {
            try FileManager.default.copyItem(at: repoRoot.appendingPathComponent("apple/Scripts/\(name)"),
                                            to: sharedScripts.appendingPathComponent(name))
        }
        let scripts = macos.appendingPathComponent("Scripts")
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        for name in ["build-input-method.sh", "verify-navigation-bundle.sh", "release-gates.sh", "validate-emoji-resource.py", "verify-voice-metadata.py", "make-app-icon.sh", "prepare-local-context-model.py"] {
            try FileManager.default.copyItem(at: scriptsDir.appendingPathComponent(name), to: scripts.appendingPathComponent(name))
        }
        try "// fixture\n".write(to: macos.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try FileManager.default.copyItem(at: repoRoot.appendingPathComponent("apple/macos/Resources"),
                                        to: macos.appendingPathComponent("Resources"))
        let plistDir = macos.appendingPathComponent("Sources/MacInputMethodApp")
        try FileManager.default.createDirectory(at: plistDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: repoRoot.appendingPathComponent("apple/macos/Sources/MacInputMethodApp/Info.plist"),
            to: plistDir.appendingPathComponent("Info.plist"))
        try FileManager.default.copyItem(
            at: repoRoot.appendingPathComponent("apple/macos/LingxiHost.entitlements"),
            to: macos.appendingPathComponent("LingxiHost.entitlements"))
        // 复制本地化资源（build-input-method.sh 现在强制要求）
        let localizationSrc = repoRoot.appendingPathComponent("apple/macos/Sources/MacInputMethodApp/Localization")
        let localizationDst = plistDir.appendingPathComponent("Localization")
        try FileManager.default.copyItem(at: localizationSrc, to: localizationDst)
        let resources = plistDir.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try copyBundleIcons(to: resources)
        let design = tree.appendingPathComponent("design")
        try FileManager.default.createDirectory(at: design, withIntermediateDirectories: true)
        for name in ["logo-app-icon.svg", "logo-menubar.svg"] {
            try FileManager.default.copyItem(at: repoRoot.appendingPathComponent("design/\(name)"), to: design.appendingPathComponent(name))
        }
        let headerDir = tree.appendingPathComponent("core/crates/ffi/include")
        try FileManager.default.createDirectory(at: headerDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: headerURL, to: headerDir.appendingPathComponent("lingxi_track_a.h"))
        let out = tree.appendingPathComponent("core/data/out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try Data("fixture-seed\n".utf8).write(to: out.appendingPathComponent("seed.lx"))
        try Data("fixture-notice\n".utf8).write(to: out.appendingPathComponent("NOTICE-seed.txt"))
        try Data(Self.englishWordsFixture.utf8).write(to: out.appendingPathComponent("english-words.tsv"))
        try Data(Self.emojiAnnotationsFixture.utf8).write(to: out.appendingPathComponent("emoji-annotations.tsv"))
        try Data(Self.emojiSearchFixture.utf8).write(to: out.appendingPathComponent("emoji-search.tsv"))
        try Data(Self.emojiNoticeFixture.utf8).write(to: out.appendingPathComponent("NOTICE-emoji.txt"))
        // build-input-method.sh 现在要求 core/data/out 内的辅助码资源通过 verify_strokes.py。
        try writeSyntheticAuxiliaryResources(into: out)
        let auxiliaryTools = tree.appendingPathComponent("core/tools/auxiliary")
        try FileManager.default.createDirectory(at: auxiliaryTools, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: repoRoot.appendingPathComponent("apple/macos/Tests/Fixtures/verify-synthetic-auxiliary.py"),
            to: auxiliaryTools.appendingPathComponent("verify_strokes.py"))
        let levels = tree.appendingPathComponent("core/data/levels")
        try FileManager.default.createDirectory(at: levels, withIntermediateDirectories: true)
        try copyLevelResources(to: levels)
        let official = tree.appendingPathComponent("core/crates/engine/src/emoji/official.rs")
        try FileManager.default.createDirectory(at: official.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: repoRoot.appendingPathComponent("core/crates/engine/src/emoji/official.rs"), to: official)
        let archive = try makeArchive(names: archiveNames, into: fixture, at: "tree/core/target/release/libffi.a")
        let installRoot = fixture.path("install-root")
        let installed = installRoot.appendingPathComponent("Lingxi.app/Contents")
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        try Data("previously-installed\n".utf8).write(to: installed.appendingPathComponent("marker"))
        // git init：装好 user/email + .gitignore 排除 libffi.a，提交所有源文件。
        // libffi.a 是构建产物，不入仓；commit 内容必须与 receipt 比对的 tree 形状一致。
        let initResult = try run("/usr/bin/git", ["init", "-q", "-b", "main"], cwd: tree)
        XCTAssertEqual(initResult.status, 0, "git init 失败: \(initResult.output)")
        let gitignore = tree.appendingPathComponent(".gitignore")
        try Data("core/target/release/libffi.a\n".utf8).write(to: gitignore, options: .atomic)
        for args in [["config", "user.name", "t10-fixture"],
                     ["config", "user.email", "t10-fixture@example.invalid"],
                     ["add", "-A"],
                     ["commit", "-q", "-m", "fixture"]] as [[String]] {
            let result = try run("/usr/bin/git", args, cwd: tree)
            XCTAssertEqual(result.status, 0, "git \(args.joined(separator: " ")) 失败: \(result.output)")
        }
        return (scripts.appendingPathComponent("build-input-method.sh"), installRoot, archive)
    }

    private func treeDigest(_ root: URL) throws -> String {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey]))
        var lines: [String] = []
        for case let url as URL in enumerator {
            guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else { continue }
            lines.append(url.path.replacingOccurrences(of: root.path, with: "") + ":" + (try sha256(url)))
        }
        return lines.sorted().joined(separator: "\n")
    }

    func testUnsignedInstallIsRejectedBeforeReplacement() throws {
        let fixture = try Fixture()
        let old = try headerSymbols().filter { $0 != "lx_host_query_slice" && $0 != "lx_host_set_view" }
        let tree = try makeFakeBuildTree(fixture, archiveNames: old)
        let before = try treeDigest(tree.installRoot)
        let result = try bash(tree.script, ["--install", "--no-sign", "--dist", fixture.path("dist").path],
                              env: ["LINGXI_INSTALL_ROOT": tree.installRoot.path])
        XCTAssertNotEqual(result.status, 0, "--no-sign --install 必须在替换前被拒绝: \(result.output)")
        XCTAssertTrue(result.output.contains("--no-sign --install"), result.output)
        XCTAssertEqual(try treeDigest(tree.installRoot), before, "已安装 package 的 hash 必须保持不变")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.path("dist/Lingxi.app").path), "拒绝发生时不应已产出新 bundle")
    }

    func testNoBuildRefusesStaleOrMissingExecutable() throws {
        let fixture = try Fixture()
        let tree = try makeFakeBuildTree(fixture, archiveNames: try headerSymbols())
        let binDir = fixture.path("bin")
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        // 没有来源 receipt：在复用之前拒绝，并给出含 LingxiHost 的来源提示。
        let missing = try bash(tree.script, ["--no-build", "--bin-dir", binDir.path, "--no-sign",
                                             "--dist", fixture.path("dist").path],
                               env: ["LINGXI_INSTALL_ROOT": tree.installRoot.path])
        XCTAssertNotEqual(missing.status, 0, missing.output)
        XCTAssertTrue(missing.output.contains("LingxiHost"), missing.output)
        // 可执行文件缺符号：即使 emit 一个与坏 exe hash 匹配的 manifest，
        // 仍须在 receipt 之前的 symbol check 拒绝（与下面的
        // testNoBuildRejectsBinaryMismatchedToPriorManifest 共同覆盖符号身份门禁）。
        let badExe = try makeExecutable(names: ["unrelated_symbol"], into: fixture, at: "bin/LingxiHost")
        let receipt = try emitManifest(for: tree, exe: badExe, into: fixture, label: "bad-exe")
        let wrong = try bash(tree.script, ["--no-build", "--bin-dir", binDir.path, "--manifest", receipt.manifest.path,
                                           "--no-sign", "--dist", fixture.path("dist").path],
                             env: ["LINGXI_INSTALL_ROOT": tree.installRoot.path])
        XCTAssertNotEqual(wrong.status, 0, "--no-build 复用的可执行文件必须通过符号校验: \(wrong.output)")
        XCTAssertTrue(wrong.output.contains("lx_host_query_slice"), wrong.output)
    }

    /// 真实 Rust 归档有几十万字符串；小夹具曾掩盖「grep -q 提前退出 → strings SIGPIPE → pipefail 误判缺符号」。
    /// 这里用远超管道缓冲的大归档复现该形态：符号在头部，后面跟大量无关字符串。
    func testArchiveSymbolCheckSurvivesLargeStringTables() throws {
        let fixture = try Fixture()
        let names = try headerSymbols()
        let filler = (0..<40_000).map { "unrelated_padding_symbol_\($0)" }
        let archive = try makeArchive(names: names + filler, into: fixture, at: "core/target/release/libffi.a")
        let size = try FileManager.default.attributesOfItem(atPath: archive.path)[.size] as? Int ?? 0
        XCTAssertGreaterThan(size, 1_000_000, "夹具归档应足够大以复现管道缓冲问题")
        for _ in 0..<5 {
            let result = try bash(verifier, ["--check-archive", "--archive", archive.path, "--header", headerURL.path])
            XCTAssertEqual(result.status, 0, "大归档上必须稳定通过: \(result.output)")
        }
        let missingOne = try makeArchive(names: names.filter { $0 != "lx_host_set_view" } + filler, into: fixture, at: "old/libffi.a")
        let rejected = try bash(verifier, ["--check-archive", "--archive", missingOne.path, "--header", headerURL.path])
        XCTAssertNotEqual(rejected.status, 0, rejected.output)
        XCTAssertTrue(rejected.output.contains("lx_host_set_view"), rejected.output)
        XCTAssertFalse(rejected.output.contains("lx_host_query_slice"), "只应点名真正缺失的符号: \(rejected.output)")
    }

    /// 真实 Rust LLVM 22 归档（Apple nm 读不了）上的符号检查；归档不在场是资源缺失，明确 skip，不算通过。
    func testRealRustArchiveContainsNavigationSymbolsWhenPresent() throws {
        let archive = repoRoot.appendingPathComponent("core/target/release/libffi.a")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: archive.path),
                          "资源门禁：core/target/release/libffi.a 不存在（先 cargo build -p ffi --release）；本项未验证")
        let result = try bash(verifier, ["--check-archive", "--archive", archive.path, "--header", headerURL.path])
        XCTAssertEqual(result.status, 0, "真实 libffi.a 必须含头文件声明的全部符号: \(result.output)")
    }

    // MARK: - 门禁 b) / c)：验证器拒绝伪造 / 空头 / 伪 archive / 伪 Mach-O

    func testVerifierRejectsEmptyHeaderInCheckArchive() throws {
        let fixture = try Fixture()
        let symbols = try headerSymbols()
        let archive = try makeArchive(names: symbols, into: fixture, at: "fake/libffi.a")
        let empty = fixture.path("empty.h")
        try Data().write(to: empty, options: .atomic)
        let result = try bash(verifier, ["--check-archive", "--archive", archive.path, "--header", empty.path])
        XCTAssertNotEqual(result.status, 0, "空 header 不得通过（vacuously PASS）: \(result.output)")
        XCTAssertTrue(result.output.contains("空"), "应指明 header 为空: \(result.output)")
    }

    func testVerifierRejectsHeaderWithoutAnyLxSymbols() throws {
        let fixture = try Fixture()
        let symbols = try headerSymbols()
        let archive = try makeArchive(names: symbols, into: fixture, at: "fake/libffi.a")
        let header = fixture.path("nonav.h")
        try Data("// 没有任何 lx_* 符号\n".utf8).write(to: header, options: .atomic)
        let result = try bash(verifier, ["--check-archive", "--archive", archive.path, "--header", header.path])
        XCTAssertNotEqual(result.status, 0, "无 lx_* 符号的 header 不得通过: \(result.output)")
        XCTAssertTrue(result.output.contains("没有解析出任何 lx_"), "应指明 header 没解析出 lx_*: \(result.output)")
    }

    func testVerifierRejectsHeaderMissingRequiredNavigationSymbols() throws {
        let fixture = try Fixture()
        let symbols = try headerSymbols()
        let archive = try makeArchive(names: symbols, into: fixture, at: "fake/libffi.a")
        // 声明 lx_host_create / lx_host_destroy 等“非导航”符号，缺 query_slice / set_view。
        let header = fixture.path("partial.h")
        let body = """
        LxStatus lx_host_create(void);
        void lx_host_destroy(void);
        LxStatus lx_host_process(void);
        LxStatus lx_host_persist(void);
        LxStatus lx_host_maintain(void);
        """
        try Data(body.utf8).write(to: header, options: .atomic)
        let result = try bash(verifier, ["--check-archive", "--archive", archive.path, "--header", header.path])
        XCTAssertEqual(result.status, 3, "缺导航必需符号的 header 必须阻塞: \(result.output)")
        XCTAssertTrue(result.output.contains("lx_host_query_slice"), "应点名 query_slice 缺失: \(result.output)")
        XCTAssertTrue(result.output.contains("lx_host_set_view"), "应点名 set_view 缺失: \(result.output)")
    }

    func testVerifierRejectsPlainTextMasqueradingAsArchive() throws {
        let fixture = try Fixture()
        let fake = fixture.path("fake-libffi.a")
        // 文本文件含相同符号名字串：旧 strings 路径会判为有符号，结构校验必须先否定。
        let body = "_lx_host_query_slice\n_lx_host_set_view\n_lx_host_create\n"
        try Data(body.utf8).write(to: fake, options: .atomic)
        let result = try bash(verifier, ["--check-archive", "--archive", fake.path, "--header", headerURL.path])
        XCTAssertNotEqual(result.status, 0, "文本伪 archive 不得通过: \(result.output)")
        XCTAssertTrue(result.output.contains("不是 ar 归档"), "应指明不是 ar 归档: \(result.output)")
    }

    func testVerifierRejectsPlainTextMasqueradingAsExecutable() throws {
        let fixture = try Fixture()
        let fake = fixture.path("fake-host")
        try Data("_lx_host_query_slice\n_lx_host_set_view\n".utf8).write(to: fake, options: .atomic)
        let result = try bash(verifier, ["--check-executable", fake.path, "--header", headerURL.path])
        XCTAssertNotEqual(result.status, 0, "文本伪可执行文件不得通过: \(result.output)")
        XCTAssertTrue(result.output.contains("Mach-O"), "应指明不是 Mach-O: \(result.output)")
    }

    // MARK: - 门禁 d)：--no-build receipt 身份

    /// 在 fake build tree 上 emit 一个与给定 exe 配套的 manifest；供 receipt 类测试复用。
    /// manifest 记录当前产物的真实 hash，但独立 emit 没有 gate 登记，不能作为复用 receipt。
    private struct FakeReceipt {
        let binDir: URL
        let executable: URL
        let manifest: URL
        let treeRoot: URL
    }

    private func emitManifest(for tree: (script: URL, installRoot: URL, archive: URL),
                              exe: URL, into fixture: Fixture, label: String) throws -> FakeReceipt {
        let treeRoot = tree.script
            .deletingLastPathComponent()  // Scripts
            .deletingLastPathComponent()  // macos
            .deletingLastPathComponent()  // apple
            .deletingLastPathComponent()  // tree
        let headerInTree = treeRoot.appendingPathComponent("core/crates/ffi/include/lingxi_track_a.h")
        let binDir = fixture.path("bin-\(label)")
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        let exeInBin = binDir.appendingPathComponent("LingxiHost")
        try? FileManager.default.removeItem(at: exeInBin)
        try FileManager.default.copyItem(at: exe, to: exeInBin)
        let app = fixture.path("candidate-\(label)/Lingxi.app")
        let contents = app.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        let macos = contents.appendingPathComponent("MacOS")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
        try Data("APPL????".utf8).write(to: contents.appendingPathComponent("PkgInfo"))
        let plist = try Data(contentsOf: repoRoot.appendingPathComponent("apple/macos/Sources/MacInputMethodApp/Info.plist"))
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        try Data("seed\n".utf8).write(to: resources.appendingPathComponent("seed.lx"))
        try Data("NOTICE\n".utf8).write(to: resources.appendingPathComponent("NOTICE-seed.txt"))
        try Data(Self.emojiSearchFixture.utf8).write(to: resources.appendingPathComponent("emoji-search.tsv"))
        try Data(Self.englishWordsFixture.utf8).write(to: resources.appendingPathComponent("english-words.tsv"))
        try Data(Self.emojiAnnotationsFixture.utf8).write(to: resources.appendingPathComponent("emoji-annotations.tsv"))
        try Data(Self.emojiNoticeFixture.utf8).write(to: resources.appendingPathComponent("NOTICE-emoji.txt"))
        try copyLevelResources(to: resources)
        try writeSyntheticAuxiliaryResources(into: resources)
        try copyRuntimeNotices(to: resources)
        try copyBundleIcons(to: resources)
        try FileManager.default.copyItem(at: exe, to: macos.appendingPathComponent("LingxiHost"))
        let manifest = resources.appendingPathComponent("navigation-build.json")
        let emit = try bash(tree.script.deletingLastPathComponent().appendingPathComponent("verify-navigation-bundle.sh"), ["--emit-manifest", "--bundle", app.path, "--manifest", manifest.path,
                                       "--repo-root", treeRoot.path, "--archive", tree.archive.path,
                                       "--header", headerInTree.path, "--configuration", "fixture"])
        XCTAssertEqual(emit.status, 0, "夹具 manifest emit 失败: \(emit.output)")
        return FakeReceipt(binDir: binDir, executable: exeInBin, manifest: manifest, treeRoot: treeRoot)
    }

    func testNoBuildRefusesWithoutPriorManifest() throws {
        let fixture = try Fixture()
        let tree = try makeFakeBuildTree(fixture, archiveNames: try headerSymbols())
        let binDir = fixture.path("bin")
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        _ = try makeExecutable(names: try headerSymbols(), into: fixture, at: "bin/LingxiHost")
        let result = try bash(tree.script, ["--no-build", "--bin-dir", binDir.path, "--no-sign",
                                            "--dist", fixture.path("dist").path],
                              env: ["LINGXI_INSTALL_ROOT": tree.installRoot.path])
        XCTAssertNotEqual(result.status, 0, "--no-build 缺 --manifest 必须拒绝: \(result.output)")
        XCTAssertTrue(result.output.contains("manifest"), "应指明缺 --manifest: \(result.output)")
    }

    func testNoBuildRejectsFreshlyEmittedManifestEvenWhenArtifactsMatch() throws {
        let fixture = try Fixture()
        let tree = try makeFakeBuildTree(fixture, archiveNames: try headerSymbols())
        let exe = try makeExecutable(names: try headerSymbols(), into: fixture, at: "src-exe")
        let receipt = try emitManifest(for: tree, exe: exe, into: fixture, label: "matched")
        let result = try bash(tree.script, ["--no-build", "--bin-dir", receipt.binDir.path,
                                            "--manifest", receipt.manifest.path,
                                            "--no-sign", "--dist", fixture.path("dist").path],
                              env: ["LINGXI_INSTALL_ROOT": tree.installRoot.path])
        XCTAssertNotEqual(result.status, 0, "现场 emit 不能代替 guarded build receipt: \(result.output)")
        XCTAssertTrue(result.output.contains("receipt"), result.output)
    }

    func testNoBuildRejectsBinaryMismatchedToPriorManifest() throws {
        let fixture = try Fixture()
        let tree = try makeFakeBuildTree(fixture, archiveNames: try headerSymbols())
        let goodExe = try makeExecutable(names: try headerSymbols(), into: fixture, at: "good-exe")
        let receipt = try emitManifest(for: tree, exe: goodExe, into: fixture, label: "binary-mismatch")
        // 保留全部必需符号，只改变二进制 hash，让拒绝点落在 receipt hash 校验。
        try? FileManager.default.removeItem(at: receipt.executable)
        _ = try makeExecutable(names: try headerSymbols() + ["extra_marker"], into: fixture,
                               at: "bin-binary-mismatch/LingxiHost")
        let result = try bash(tree.script, ["--no-build", "--bin-dir", receipt.binDir.path,
                                            "--manifest", receipt.manifest.path,
                                            "--no-sign", "--dist", fixture.path("dist").path],
                              env: ["LINGXI_INSTALL_ROOT": tree.installRoot.path])
        XCTAssertNotEqual(result.status, 0, "binary 与 manifest 不一致必须拒绝: \(result.output)")
        XCTAssertTrue(result.output.contains("executable sha256 与 manifest 不一致"),
                      "应指明 binary sha256 不一致: \(result.output)")
    }

    func testNoBuildRejectsArchiveMismatchedToPriorManifest() throws {
        let fixture = try Fixture()
        let tree = try makeFakeBuildTree(fixture, archiveNames: try headerSymbols())
        let exe = try makeExecutable(names: try headerSymbols(), into: fixture, at: "ok-exe")
        let receipt = try emitManifest(for: tree, exe: exe, into: fixture, label: "archive-mismatch")
        // 替换 build tree 里的 libffi.a 为另一个不同 hash 的归档。
        try? FileManager.default.removeItem(at: tree.archive)
        _ = try makeArchive(names: ["only_unrelated_marker"], into: fixture, at: "tree/core/target/release/libffi.a")
        let result = try bash(tree.script, ["--no-build", "--bin-dir", receipt.binDir.path,
                                            "--manifest", receipt.manifest.path,
                                            "--no-sign", "--dist", fixture.path("dist").path],
                              env: ["LINGXI_INSTALL_ROOT": tree.installRoot.path])
        XCTAssertNotEqual(result.status, 0, "archive 与 manifest 不一致必须拒绝: \(result.output)")
        XCTAssertTrue(result.output.contains("archive sha256") || result.output.contains("archive"),
                      "应指明 archive sha256 不一致: \(result.output)")
    }

    func testNoBuildRejectsHeaderMismatchedToPriorManifest() throws {
        let fixture = try Fixture()
        let tree = try makeFakeBuildTree(fixture, archiveNames: try headerSymbols())
        let exe = try makeExecutable(names: try headerSymbols(), into: fixture, at: "h-exe")
        let receipt = try emitManifest(for: tree, exe: exe, into: fixture, label: "header-mismatch")
        // 保留全部 ABI 声明，只追加注释改变 hash，避免先被符号门禁拒绝。
        let headerInTree = receipt.treeRoot.appendingPathComponent("core/crates/ffi/include/lingxi_track_a.h")
        let originalHeader = try String(contentsOf: headerInTree, encoding: .utf8)
        try Data((originalHeader + "\n// 在 emit-manifest 之后追加注释\n").utf8)
            .write(to: headerInTree, options: .atomic)
        let result = try bash(tree.script, ["--no-build", "--bin-dir", receipt.binDir.path,
                                            "--manifest", receipt.manifest.path,
                                            "--no-sign", "--allow-dirty", "--dist", fixture.path("dist").path],
                              env: ["LINGXI_INSTALL_ROOT": tree.installRoot.path])
        XCTAssertNotEqual(result.status, 0, "header 与 manifest 不一致必须拒绝: \(result.output)")
        XCTAssertTrue(result.output.contains("header sha256 不一致"),
                      "应指明 header sha256 不一致: \(result.output)")
    }
}
