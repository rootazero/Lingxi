import CryptoKit
import Foundation
import Testing

/// Packaging only: reuse the existing real Mach-O/ar/git fixtures, never load a model.
struct LocalContextPackagingTests {
    private var harness: BundleCompatibilityTests {
        BundleCompatibilityTests()
    }
    private let notices = ["LICENSE-ORT-MIT.txt", "ORT-ThirdPartyNotices.txt"]

    @Test func missingRuntimeNoticesAreRejected() throws {
        let fixture = try BundleCompatibilityTests.Fixture()
        let bundle = try harness.makeMatchedBundle(fixture)
        for name in notices {
            let resource = bundle.app.appendingPathComponent("Contents/Resources/LocalContextModel/\(name)")
            if FileManager.default.fileExists(atPath: resource.path) {
                try FileManager.default.removeItem(at: resource)
            }
        }
        let result = try harness.verify(bundle)
        #expect(result.status != 0, "A freshly emitted manifest must not legitimize absent ORT notices")
    }

    @Test func noticesDoNotBypassRequiredBundleSignature() throws {
        let fixture = try BundleCompatibilityTests.Fixture()
        let bundle = try harness.makeMatchedBundle(fixture)
        let result = try harness.verify(bundle, extra: ["--require-signature"])
        #expect(result.status != 0)
        #expect(result.output.contains("codesign --verify --strict"))
    }

    @Test func fixedModelPackagePasses() throws {
        let fixture = try BundleCompatibilityTests.Fixture()
        let bundle = try harness.makeMatchedBundle(fixture)
        let scripts = try toyPackage(fixture, bundle: bundle)
        let result = try verify(bundle, scripts: scripts)
        #expect(result.status == 0, "\(result.output)")
    }

    @Test func noticeOnlyCopyPassesWithoutModelManifest() throws {
        let fixture = try BundleCompatibilityTests.Fixture()
        let bundle = try harness.makeMatchedBundle(fixture)
        let directory = bundle.app.appendingPathComponent("Contents/Resources/LocalContextModel")
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        try prepare(harness.scriptsDir, ["--copy-runtime-notices", directory.path])
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == notices.sorted())
        for name in notices {
            let source = harness.repoRoot.appendingPathComponent("apple/macos/Resources/LocalContextModel/\(name)")
            #expect(try Data(contentsOf: directory.appendingPathComponent(name)) == Data(contentsOf: source))
        }
        try emit(bundle, scripts: harness.scriptsDir)
        let result = try harness.verify(bundle)
        #expect(result.status == 0, "\(result.output)")
        let object = try manifest(bundle)
        let generated = try #require(object["generated"] as? [String: Any])
        #expect(generated["ortLicenseSha256"] != nil)
        #expect(generated["ortThirdPartyNoticesSha256"] != nil)
        #expect(generated["localContextManifestSha256"] == nil)
    }

    @Test func noticeCopyRejectsCorruptSourceWithoutCreatingDestination() throws {
        let fixture = try BundleCompatibilityTests.Fixture()
        let macos = fixture.path("notice-source")
        let scripts = macos.appendingPathComponent("Scripts")
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: harness.scriptsDir.appendingPathComponent("prepare-local-context-model.py"),
                                        to: scripts.appendingPathComponent("prepare-local-context-model.py"))
        try FileManager.default.copyItem(at: harness.repoRoot.appendingPathComponent("apple/macos/Resources"),
                                        to: macos.appendingPathComponent("Resources"))
        let source = macos.appendingPathComponent("Resources/LocalContextModel/\(notices[0])")
        var data = try Data(contentsOf: source)
        data[0] ^= 1
        try data.write(to: source)
        let destination = fixture.path("notice-copy")
        let result = try harness.run("/usr/bin/env", ["python3", "-I", scripts.appendingPathComponent("prepare-local-context-model.py").path,
                                                     "--copy-runtime-notices", destination.path])
        #expect(result.status != 0)
        #expect(!FileManager.default.fileExists(atPath: destination.path))
    }

    @Test(arguments: ["missing-license", "missing-third-party", "changed-license", "changed-third-party"])
    func noticeDamageCannotBeBlessedByFreshManifest(mutation: String) throws {
        let fixture = try BundleCompatibilityTests.Fixture()
        let bundle = try harness.makeMatchedBundle(fixture)
        let name = mutation.contains("license") ? notices[0] : notices[1]
        let resource = bundle.app.appendingPathComponent("Contents/Resources/LocalContextModel/\(name)")
        if mutation.hasPrefix("missing") {
            try FileManager.default.removeItem(at: resource)
        } else {
            var data = try Data(contentsOf: resource)
            data[0] ^= 1
            try data.write(to: resource)
        }
        // Both the fixed pins and the generated-evidence path must reject damage.
        #expect(try harness.verify(bundle).status != 0)
        let emit = try harness.bash(harness.scriptsDir.appendingPathComponent("verify-navigation-bundle.sh"),
                                    arguments(bundle, emit: true))
        #expect(emit.status != 0, "Fresh manifest accepted damaged runtime notices")
    }

    @Test(arguments: ["missing-graph", "missing-vocab", "missing-manifest", "changed-graph", "changed-manifest",
                      "removed-model-keep-notices", "self-reported-hash",
                      "adjacent-json", "nested-graph", "nested-old-allowed-name", "missing-license", "changed-third-party"])
    func modelPackageDamageIsRejected(mutation: String) throws {
        let fixture = try BundleCompatibilityTests.Fixture()
        let bundle = try harness.makeMatchedBundle(fixture)
        let scripts = try toyPackage(fixture, bundle: bundle)
        try #require(try verify(bundle, scripts: scripts).status == 0)
        let resources = bundle.app.appendingPathComponent("Contents/Resources")
        let directory = resources.appendingPathComponent("LocalContextModel")
        switch mutation {
        case "missing-graph": try FileManager.default.removeItem(at: directory.appendingPathComponent("lm_step.ort"))
        case "missing-vocab": try FileManager.default.removeItem(at: directory.appendingPathComponent("vocab.json"))
        case "missing-manifest": try FileManager.default.removeItem(at: directory.appendingPathComponent("manifest.json"))
        case "missing-license": try FileManager.default.removeItem(at: directory.appendingPathComponent(notices[0]))
        case "changed-graph": try Data("changed toy graph".utf8).write(to: directory.appendingPathComponent("lm_step.ort"))
        case "changed-third-party": try Data("changed".utf8).write(to: directory.appendingPathComponent(notices[1]))
        case "changed-manifest":
            let path = directory.appendingPathComponent("manifest.json")
            try (Data(contentsOf: path) + Data("\n".utf8)).write(to: path)
        case "removed-model-keep-notices":
            for name in try FileManager.default.contentsOfDirectory(atPath: directory.path) where !notices.contains(name) {
                try FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        case "self-reported-hash":
            let graph = directory.appendingPathComponent("lm_step.ort")
            try Data("forged graph".utf8).write(to: graph)
            let path = directory.appendingPathComponent("manifest.json")
            var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
            var files = try #require(object["files"] as? [String: [String: Any]])
            files["lm_step.ort"] = try identity(graph)
            object["files"] = files
            try JSONSerialization.data(withJSONObject: object).write(to: path)
        default:
            let relative = mutation == "adjacent-json" ? "model.json"
                : mutation == "nested-graph" ? "LocalContextModel/nested/lm_step.ort" : "nested/seed.lx"
            let path = resources.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("impostor".utf8).write(to: path)
        }
        let result = try verify(bundle, scripts: scripts)
        #expect(result.status != 0, "Accepted \(mutation)")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LINGXI_PACKAGING_MODEL_DIR"] != nil,
                   "Requires explicit LINGXI_PACKAGING_MODEL_DIR; copy/hash only, never inference"))
    func actualPinnedModelPackagePassesWithoutInference() throws {
        let source = try #require(ProcessInfo.processInfo.environment["LINGXI_PACKAGING_MODEL_DIR"])
        let fixture = try BundleCompatibilityTests.Fixture()
        let bundle = try harness.makeMatchedBundle(fixture)
        let directory = bundle.app.appendingPathComponent("Contents/Resources/LocalContextModel")
        try FileManager.default.removeItem(at: directory)
        try prepare(harness.scriptsDir, ["--copy", source, directory.path])
        try emit(bundle, scripts: harness.scriptsDir)
        #expect(try harness.verify(bundle).status == 0)
    }

    // Only this isolated authored fixture uses miniature model bytes and a toy owning manifest.
    // Production scripts have no injection flag or fallback for the fixed repository pins.
    private func toyPackage(_ fixture: BundleCompatibilityTests.Fixture,
                            bundle: BundleCompatibilityTests.Bundle) throws -> URL {
        let macos = fixture.path("toy/macos")
        let auxiliaryTools = fixture.path("core/tools/auxiliary")
        try FileManager.default.createDirectory(at: auxiliaryTools, withIntermediateDirectories: true)
        try FileManager.default.copyItem(
            at: harness.repoRoot.appendingPathComponent("apple/macos/Tests/Fixtures/verify-synthetic-auxiliary.py"),
            to: auxiliaryTools.appendingPathComponent("verify_strokes.py")
        )
        let sharedScripts = fixture.path("Scripts")
        try FileManager.default.createDirectory(at: sharedScripts, withIntermediateDirectories: true)
        for name in ["cargo-guarded.sh", "cargo-memory-guard.sh"] {
            try FileManager.default.copyItem(at: harness.repoRoot.appendingPathComponent("apple/Scripts/\(name)"),
                                            to: sharedScripts.appendingPathComponent(name))
        }
        let scripts = macos.appendingPathComponent("Scripts")
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        for name in ["prepare-local-context-model.py", "verify-navigation-bundle.sh", "release-gates.sh",
                     "validate-emoji-resource.py", "verify-voice-metadata.py"] {
            try FileManager.default.copyItem(at: harness.scriptsDir.appendingPathComponent(name),
                                            to: scripts.appendingPathComponent(name))
        }
        let source = macos.appendingPathComponent("Resources/LocalContextModel")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: harness.repoRoot.appendingPathComponent("apple/macos/Resources/LocalContextModel"),
                                        to: source)
        let toy = ["lm_step.ort": "original toy graph", "model.json": "{\"toy\":true}", "vocab.json": "{\"toy\":1}"]
        for (name, value) in toy { try Data(value.utf8).write(to: source.appendingPathComponent(name)) }
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: source.appendingPathComponent("manifest.json"))) as? [String: Any])
        var files = try #require(object["files"] as? [String: [String: Any]])
        for name in toy.keys { files[name] = try identity(source.appendingPathComponent(name)) }
        object["files"] = files
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: source.appendingPathComponent("manifest.json"))
        let directory = bundle.app.appendingPathComponent("Contents/Resources/LocalContextModel")
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        try prepare(scripts, ["--copy", source.path, directory.path])
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 8)
        try emit(bundle, scripts: scripts)
        return scripts
    }

    private func identity(_ path: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: path)
        return ["bytes": data.count, "sha256": SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()]
    }
    private func manifest(_ bundle: BundleCompatibilityTests.Bundle) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: bundle.manifest)) as? [String: Any])
    }
    private func prepare(_ scripts: URL, _ args: [String]) throws {
        let result = try harness.run("/usr/bin/env", ["python3", "-I", scripts.appendingPathComponent("prepare-local-context-model.py").path] + args)
        try #require(result.status == 0, "\(result.output)")
    }
    private func arguments(_ bundle: BundleCompatibilityTests.Bundle, emit: Bool = false) -> [String] {
        (emit ? ["--emit-manifest"] : []) + ["--bundle", bundle.app.path, "--manifest", bundle.manifest.path,
                                            "--repo-root", bundle.repo.path, "--archive", bundle.archive.path]
    }
    private func emit(_ bundle: BundleCompatibilityTests.Bundle, scripts: URL) throws {
        let result = try harness.bash(scripts == harness.scriptsDir ? harness.fixtureVerifier(repo: bundle.repo) : scripts.appendingPathComponent("verify-navigation-bundle.sh"), arguments(bundle, emit: true))
        try #require(result.status == 0, "\(result.output)")
    }
    private func verify(_ bundle: BundleCompatibilityTests.Bundle, scripts: URL) throws -> BundleCompatibilityTests.Run {
        try harness.bash(scripts == harness.scriptsDir ? harness.fixtureVerifier(repo: bundle.repo) : scripts.appendingPathComponent("verify-navigation-bundle.sh"), arguments(bundle))
    }
}
