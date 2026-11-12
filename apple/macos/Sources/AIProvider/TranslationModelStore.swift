import CryptoKit
import Foundation

public actor TranslationModelStore {
    public static let shared = TranslationModelStore()
    private var installation: Task<URL, Error>?

    public static func verify(_ url: URL) async throws {
        try await Task.detached(priority: .utility) {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, values.fileSize == Int(HYMTModelCatalog.size) else { throw LocalTranslationError.invalidModel }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var hash = SHA256()
            while let data = try file.read(upToCount: 1_048_576), !data.isEmpty {
                try Task.checkCancellation()
                hash.update(data: data)
            }
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == HYMTModelCatalog.sha256 else {
                throw LocalTranslationError.invalidModel
            }
        }.value
    }

    public func install() async throws -> URL {
        if let installation { return try await installation.value }
        let task = Task<URL, Error> {
            let destination = HYMTModelCatalog.installedURL
            if FileManager.default.fileExists(atPath: destination.path), (try? await Self.verify(destination)) != nil { return destination }
            let (temporary, response) = try await URLSession.shared.download(from: HYMTModelCatalog.downloadURL)
            defer { try? FileManager.default.removeItem(at: temporary) }
            guard let response = response as? HTTPURLResponse, response.statusCode == 200 else { throw LocalTranslationError.invalidModel }
            try Task.checkCancellation()
            try await Self.verify(temporary)
            let directory = destination.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let staged = directory.appendingPathComponent(UUID().uuidString + ".partial")
            defer { try? FileManager.default.removeItem(at: staged) }
            try FileManager.default.copyItem(at: temporary, to: staged)
            try Task.checkCancellation()
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: staged)
            } else {
                try FileManager.default.moveItem(at: staged, to: destination)
            }
            return destination
        }
        installation = task
        defer { installation = nil }
        return try await task.value
    }

    public func cancelInstallation() { installation?.cancel() }
}
