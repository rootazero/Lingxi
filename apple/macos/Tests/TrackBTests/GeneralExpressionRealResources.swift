import Foundation
import RustHostBridge

/// Explicit resource selection for the reported-only real-dictionary diagnostic.
/// The diagnostic accepts only readable `.lx` regular files and never creates a
/// dictionary from fixture text. Paths are recorded as metadata, while file contents
/// remain owned by the production Rust loader.
struct GeneralExpressionRealResources: Equatable, Sendable {
    let basePath: String
    let extensionPaths: [String]
    let source: String

    enum Error: Swift.Error, Equatable, CustomStringConvertible {
        case missingBasePath
        case unreadableResource(String)
        case invalidResourceType(String)

        var description: String {
            switch self {
            case .missingBasePath: return "real-resource-base-path-missing"
            case let .unreadableResource(path):
                return "real-resource-unreadable:\(URL(fileURLWithPath: path).lastPathComponent)"
            case let .invalidResourceType(path):
                return "real-resource-not-lx:\(URL(fileURLWithPath: path).lastPathComponent)"
            }
        }
    }

    /// Loads explicit overrides when provided; otherwise uses the same installed
    /// resource resolver as production. A base resource is always required.
    static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundle: Bundle = .main,
        applicationSupportDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> GeneralExpressionRealResources {
        let explicitBase = environment["LINGXI_EXPRESSION_REAL_BASE_PATH"]
            .flatMap { $0.isEmpty ? nil : $0 }
        let installed = HostConfig.installedBundle(
            bundle: bundle,
            applicationSupportDirectory: applicationSupportDirectory,
            fileManager: fileManager,
            pageSize: 45
        )
        let base = explicitBase ?? installed.dictPath
        guard !base.isEmpty else { throw Error.missingBasePath }
        try validate(base, fileManager: fileManager)

        let explicitExtensions = environment["LINGXI_EXPRESSION_REAL_DOMAIN_PATHS"]
            .map { value in
                value.split(whereSeparator: { $0 == ":" || $0 == "\n" })
                    .map(String.init).filter { !$0.isEmpty }
            }
        let extensions = explicitExtensions ?? installed.domainPaths
        for path in extensions { try validate(path, fileManager: fileManager) }

        return GeneralExpressionRealResources(
            basePath: base,
            extensionPaths: extensions,
            source: explicitBase == nil && explicitExtensions == nil
                ? "production-installed-resolver" : "explicit-environment"
        )
    }

    func hostConfig(learnDir: String, scheme: UInt32) -> HostConfig {
        HostConfig(
            dictPath: basePath,
            learnDir: learnDir,
            pageSize: 45,
            scheme: scheme,
            domainPaths: extensionPaths
        )
    }

    var safeMetadata: [String: Any] {
        [
            "source": source,
            "base_path": basePath,
            "extension_paths": extensionPaths,
            "base_file": URL(fileURLWithPath: basePath).lastPathComponent,
            "extension_files": extensionPaths.map { URL(fileURLWithPath: $0).lastPathComponent }
        ]
    }

    private static func validate(_ path: String, fileManager: FileManager) throws {
        guard fileManager.isReadableFile(atPath: path) else {
            throw Error.unreadableResource(path)
        }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw Error.unreadableResource(path)
        }
        guard URL(fileURLWithPath: path).pathExtension.lowercased() == "lx" else {
            throw Error.invalidResourceType(path)
        }
    }
}

extension GeneralExpressionRealResources.Error: LocalizedError {
    var errorDescription: String? { description }
}
