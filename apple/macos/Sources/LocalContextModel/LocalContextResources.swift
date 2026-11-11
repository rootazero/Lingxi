import CryptoKit
import Foundation

internal enum LocalContextResources {
    // Kept in sync with the offline preparation manifest; none of these are runtime URLs.
    static let files: [String: (Int, String)] = [
        "lm_step.ort": (30_834_960, "827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f"),
        "model.json": (954, "fdeb4f150fd6a9f937b130ccef4f3248436a9b783202e125fd0a2d1fe3661283"),
        "vocab.json": (85_613, "d7fb2e70de9f0c2c65b822a8fbf604655bfef6d0dcd8f1975d73f1cd5ea7f038"),
        "NOTICE": (2_302, "e120d424d4d7d8cc006c7adcd02a748e83a07cdae8f35f31fefd431e56168d1e"),
        "LICENSE-Apache-2.0.txt": (11_358, "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"),
        "LICENSE-ORT-MIT.txt": (1_073, "2f07c72751aed99790b8a4869cf2311df85a860b22ded05fa22803587a48922c"),
        "ORT-ThirdPartyNotices.txt": (325_054, "0e07b95f3a8d6230037707c5c4a2b554d12c4cb67369669ac255635528ffcee2")
    ]

    static func verify(_ directory: URL) throws {
        do {
            for (name, (size, hash)) in files {
                let file = directory.appendingPathComponent(name)
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                guard (attributes[.size] as? NSNumber)?.intValue == size else { throw LocalContextModelError.unavailable }
                let actual = SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
                guard actual == hash else { throw LocalContextModelError.unavailable }
            }
        } catch { throw LocalContextModelError.unavailable }
    }
}
