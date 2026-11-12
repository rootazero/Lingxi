import Foundation

public enum HYMTModelCatalog {
    public static let revision = "265b2e615a7dc9b06c435dc878829ad99a512ba2"
    public static let filename = "HY-MT1.5-1.8B-Q8_0.gguf"
    public static let size: UInt64 = 1_908_528_288
    public static let sha256 = "6789b06d0902f2f5312c0e1703d56ccbddfcfb6c653d22519b7c720f7db9a98e"
    public static let downloadURL = URL(string: "https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF/resolve/\(revision)/\(filename)")!
    public static let licenseURL = URL(string: "https://huggingface.co/tencent/HY-MT1.5-1.8B-GGUF/blob/\(revision)/License.txt")!
    public static let installedURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Lingxi/Models/\(revision)/\(filename)")
}

public enum LocalTranslationError: Error {
    case modelNotInstalled, invalidModel, helperMissing, helperExited, malformedReply, inferenceFailed
}
