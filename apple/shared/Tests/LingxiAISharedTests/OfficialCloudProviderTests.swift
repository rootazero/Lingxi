import Foundation
import Testing
import LingxiAIShared

struct OfficialCloudProviderTests {
    @Test func presetsUseTheSameParser() throws {
        #expect(CloudEndpoint.defaultOrigin == "https://api.deepseek.com")
        for host in ["api.deepseek.com", "api.minimaxi.com", "api.deepseek.com.example.com", "deepseek.com"] {
            let endpoint = try CloudEndpoint(" HTTPS://\(host.uppercased()):443/chat/completions ")
            #expect(endpoint.origin == "https://" + host)
        }
    }

    @Test func rejectsMalformedAddresses() {
        for raw in ["", "api.deepseek.com", "//api.deepseek.com", "http://api.deepseek.com", "ftp://api.minimaxi.com",
                    "https://api.minimaxi.com.", "https://user@api.deepseek.com", "https://user:pass@api.minimaxi.com",
                    "https://@api.deepseek.com", "https://api.minimaxi.com#", "https://api.minimaxi.com#fragment",
                    "\nhttps://api.minimaxi.com", "https://api.deepseek.com\t", "http://localhost"] {
            let rejected = (try? CloudEndpoint(raw)) == nil
            #expect(rejected)
        }
    }

    @Test func legacyGrantsAreLimitedToKnownPaths() throws {
        let origin = "https://example.org"
        for suffix in ["", "/v1", "/chat/completions"] {
            #expect(try CloudEndpoint(origin + suffix).matches(origin: origin, target: nil))
        }
        let saved = try CloudEndpoint(origin + "/A?x=1")
        for suffix in [":444", "/A", "/a?x=1", "/A?x=2", "/v1?"] {
            let changed = try CloudEndpoint(origin + suffix)
            #expect(!changed.matches(origin: origin, target: nil))
            #expect(!changed.matches(origin: origin, target: saved.consentTarget))
        }
    }

    @Test func cloudEndpointVectors() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../testdata/cloud-endpoints.tsv")
        for (index, row) in try String(contentsOf: file, encoding: .utf8).split(separator: "\n").enumerated() {
            let fields = row.split(separator: "\t").map(String.init)
            let raw = fields[0], expected = fields[1] == "-" ? nil : fields[1]
            let endpoint = try? CloudEndpoint(raw)
            let matches = endpoint?.consentTarget == expected && endpoint?.modelsURL?.absoluteString ==
                expected?.replacingOccurrences(of: "/chat/completions", with: "/models")
            #expect(matches, "vector \(index)")
        }
    }
}
