import Foundation

/// Resolve the table published by the real Rust learner, including legacy fixtures.
public func currentLearningTable(_ name: String, in directory: URL) throws -> URL {
    let manifest = directory.appendingPathComponent("learning-current")
    guard FileManager.default.fileExists(atPath: manifest.path) else {
        return directory.appendingPathComponent(name)
    }
    let lines = try String(contentsOf: manifest, encoding: .utf8).split(separator: "\n")
    guard lines.first == "# learning current v2" || lines.first == "# learning current v3",
          let field = lines.first(where: { $0.hasPrefix("generation=") }),
          let generation = UInt64(field.dropFirst("generation=".count)), generation > 0 else {
        throw CocoaError(.fileReadCorruptFile)
    }
    return directory.appendingPathComponent("learning-generation-\(generation)").appendingPathComponent(name)
}

/// Compare learned evidence across publications without treating a new generation ID
/// as a learning event. Tick, date and every persisted body byte remain significant.
public func publishedLearningSnapshot(in directory: URL) throws -> [String: String] {
    try Dictionary(uniqueKeysWithValues: [
        "counts.tsv", "words.tsv", "ngram.tsv", "expressions-v1.tsv", "selection-preferences-v1.tsv"
    ].map { name in
        let content = try String(contentsOf: currentLearningTable(name, in: directory), encoding: .utf8)
        var lines = content.components(separatedBy: "\n")
        lines[0] = lines[0].split(separator: " ").filter { !$0.hasPrefix("generation=") }.joined(separator: " ")
        return (name, lines.joined(separator: "\n"))
    })
}
