import Testing
import LingxiAIShared

@Suite("Shared official-origin policy")
struct OfficialCloudProviderTests {
    @Test func officialHostsAndDefaultsRemainExact() {
        #expect(OfficialCloudProvider.allowedHosts == ["api.deepseek.com", "api.minimaxi.com"])
        #expect(OfficialCloudProvider.defaultHost == "api.deepseek.com")
        #expect(OfficialCloudProvider.defaultOrigin == "https://api.deepseek.com")
        #expect(OfficialCloudProvider.allowedHostsText == "api.deepseek.com / api.minimaxi.com")
        #expect(OfficialCloudProvider.isAllowedHost("API.MINIMAXI.COM"))
        #expect(!OfficialCloudProvider.isAllowedHost("api.deepseek.com.example.com"))
    }

    @Test func canonicalOriginsAcceptOnlyOfficialHTTPSDefaults() {
        for (endpoint, expected) in [
            ("https://api.deepseek.com", "https://api.deepseek.com"),
            ("https://api.minimaxi.com/v1/chat/completions", "https://api.minimaxi.com"),
            ("HTTPS://API.DEEPSEEK.COM:443/chat/completions", "https://api.deepseek.com"),
            (" \nhttps://API.MINIMAXI.COM:443/ \t", "https://api.minimaxi.com")
        ] {
            #expect(OfficialCloudProvider.canonicalOrigin(forEndpoint: endpoint) == expected)
            #expect(OfficialCloudProvider.isAllowedOrigin(endpoint))
        }
    }

    @Test func canonicalOriginsRejectUnapprovedShapes() {
        for endpoint in [
            "", "api.deepseek.com", "//api.deepseek.com",
            "http://api.deepseek.com", "ftp://api.minimaxi.com",
            "https://example.com", "https://api.deepseek.com.example.com",
            "https://deepseek.com", "https://api.minimaxi.com.",
            "https://api.deepseek.com:444", "https://api.minimaxi.com:80",
            "https://user@api.deepseek.com", "https://user:pass@api.minimaxi.com",
            "https://@api.deepseek.com", "https://api.deepseek.com?",
            "https://api.deepseek.com?model=test", "https://api.minimaxi.com#",
            "https://api.minimaxi.com#fragment"
        ] {
            #expect(OfficialCloudProvider.canonicalOrigin(forEndpoint: endpoint) == nil)
            #expect(!OfficialCloudProvider.isAllowedOrigin(endpoint))
        }
    }
}
