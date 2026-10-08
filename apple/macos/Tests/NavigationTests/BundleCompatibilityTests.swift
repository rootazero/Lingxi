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
    private var repoRoot: URL { Self.repoRoot }
    private var scriptsDir: URL { repoRoot.appendingPathComponent("apple/macos/Scripts") }
    private var verifier: URL { scriptsDir.appendingPathComponent("verify-navigation-bundle.sh") }
    private var buildScript: URL { scriptsDir.appendingPathComponent("build-input-method.sh") }
    private var headerURL: URL { repoRoot.appendingPathComponent("core/crates/ffi/include/lingxi_track_a.h") }

    private struct Run { let status: Int32; let output: String }

    @discardableResult
    private func run(_ exe: String, _ args: [String], cwd: URL? = nil, env: [String: String] = [:]) throws -> Run {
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

    private func bash(_ script: URL, _ args: [String], cwd: URL? = nil, env: [String: String] = [:]) throws -> Run {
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
    private func headerSymbols() throws -> [String] {
        let text = try String(contentsOf: headerURL, encoding: .utf8)
        let regex = try NSRegularExpression(pattern: #"^(?:LxStatus|void|[A-Za-z_][A-Za-z0-9_ \*]*?)\s+\**(lx_[a-z0-9_]+)\("#,
                                            options: [.anchorsMatchLines])
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap {
            Range($0.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    // MARK: - 夹具

    private final class Fixture {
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

    private struct Bundle {
        let app: URL
        let manifest: URL
        let repo: URL
        let archive: URL
        let executable: URL
    }

    /// 生成一个自洽 bundle：真实 Mach-O 可执行文件 + 完整符号归档 + `--emit-manifest` 产出的 manifest。
    private func makeMatchedBundle(_ fixture: Fixture) throws -> Bundle {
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
        try FileManager.default.copyItem(
            at: repoRoot.appendingPathComponent("apple/macos/Sources/MacInputMethodApp/Info.plist"),
            to: contents.appendingPathComponent("Info.plist"))
        try Data("APPL????".utf8).write(to: contents.appendingPathComponent("PkgInfo"))
        let manifest = resources.appendingPathComponent("navigation-build.json")
        let emit = try bash(verifier, ["--emit-manifest", "--bundle", app.path, "--manifest", manifest.path,
                                       "--repo-root", repo.path, "--archive", archive.path,
                                       "--header", repo.appendingPathComponent("core/crates/ffi/include/lingxi_track_a.h").path,
                                       "--configuration", "fixture"])
        XCTAssertEqual(emit.status, 0, "夹具 manifest 生成失败: \(emit.output)")
        return Bundle(app: app, manifest: manifest, repo: repo, archive: archive, executable: exe)
    }

    private func verify(_ bundle: Bundle, extra: [String] = []) throws -> Run {
        try bash(verifier, ["--bundle", bundle.app.path, "--manifest", bundle.manifest.path,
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
        let declared = Set(try headerSymbols())
        for required in ["lx_host_create", "lx_host_process", "lx_host_query_slice", "lx_host_set_view",
                         "lx_host_persist", "lx_host_maintain", "lx_host_destroy"] {
            XCTAssertTrue(declared.contains(required), "ABI 头文件缺少 \(required)（T7 导航契约）")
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
    private func makeFakeBuildTree(_ fixture: Fixture, archiveNames: [String]) throws -> (script: URL, installRoot: URL, archive: URL) {
        let tree = fixture.path("tree")
        let macos = tree.appendingPathComponent("apple/macos")
        let scripts = macos.appendingPathComponent("Scripts")
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        for name in ["build-input-method.sh", "verify-navigation-bundle.sh"] {
            try FileManager.default.copyItem(at: scriptsDir.appendingPathComponent(name), to: scripts.appendingPathComponent(name))
        }
        try "// fixture\n".write(to: macos.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        let plistDir = macos.appendingPathComponent("Sources/MacInputMethodApp")
        try FileManager.default.createDirectory(at: plistDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: repoRoot.appendingPathComponent("apple/macos/Sources/MacInputMethodApp/Info.plist"),
            to: plistDir.appendingPathComponent("Info.plist"))
        let headerDir = tree.appendingPathComponent("core/crates/ffi/include")
        try FileManager.default.createDirectory(at: headerDir, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: headerURL, to: headerDir.appendingPathComponent("lingxi_track_a.h"))
        let out = tree.appendingPathComponent("core/data/out")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        try Data("fixture-seed\n".utf8).write(to: out.appendingPathComponent("seed.lx"))
        try Data("fixture-notice\n".utf8).write(to: out.appendingPathComponent("NOTICE-seed.txt"))
        let archive = try makeArchive(names: archiveNames, into: fixture, at: "tree/core/target/release/libffi.a")
        let installRoot = fixture.path("install-root")
        let installed = installRoot.appendingPathComponent("Lingxi.app/Contents")
        try FileManager.default.createDirectory(at: installed, withIntermediateDirectories: true)
        try Data("previously-installed\n".utf8).write(to: installed.appendingPathComponent("marker"))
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

    func testOldArchiveMissingSymbolsIsRejectedBeforeReplacement() throws {
        let fixture = try Fixture()
        let old = try headerSymbols().filter { $0 != "lx_host_query_slice" && $0 != "lx_host_set_view" }
        let tree = try makeFakeBuildTree(fixture, archiveNames: old)
        let before = try treeDigest(tree.installRoot)
        let result = try bash(tree.script, ["--install", "--no-sign", "--dist", fixture.path("dist").path],
                              env: ["LINGXI_INSTALL_ROOT": tree.installRoot.path])
        XCTAssertNotEqual(result.status, 0, "缺 lx_host_query_slice / lx_host_set_view 的旧 archive 必须在替换前被拒绝: \(result.output)")
        XCTAssertTrue(result.output.contains("lx_host_query_slice"), "应点名缺失符号: \(result.output)")
        XCTAssertTrue(result.output.contains("lx_host_set_view"), "应点名缺失符号: \(result.output)")
        XCTAssertEqual(try treeDigest(tree.installRoot), before, "已安装 package 的 hash 必须保持不变")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.path("dist/Lingxi.app").path), "拒绝发生时不应已产出新 bundle")
    }

    func testNoBuildRefusesStaleOrMissingExecutable() throws {
        let fixture = try Fixture()
        let tree = try makeFakeBuildTree(fixture, archiveNames: try headerSymbols())
        let binDir = fixture.path("bin")
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        // 没有可执行文件：必须失败，不得静默复用。
        let missing = try bash(tree.script, ["--no-build", "--bin-dir", binDir.path, "--no-sign",
                                             "--dist", fixture.path("dist").path],
                               env: ["LINGXI_INSTALL_ROOT": tree.installRoot.path])
        XCTAssertNotEqual(missing.status, 0, missing.output)
        XCTAssertTrue(missing.output.contains("LingxiHost"), missing.output)
        // 可执行文件缺符号：不能被当作导航构建。
        let exe = try makeExecutable(names: ["unrelated_symbol"], into: fixture, at: "bin/LingxiHost")
        _ = exe
        let wrong = try bash(tree.script, ["--no-build", "--bin-dir", binDir.path, "--no-sign",
                                           "--dist", fixture.path("dist").path],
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
}
