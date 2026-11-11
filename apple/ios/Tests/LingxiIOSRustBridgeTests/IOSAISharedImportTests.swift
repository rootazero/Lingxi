import Testing
import LingxiAIShared

@Test func sharedL2WireIsAvailableWithoutMacOSModules() {
    var writer = AIL2WireResultWriter()
    writer.appendTopLevelPrefix()
    #expect(writer.bytes == [4, 0, 0, 0, 5, 0, 0, 0])
    #expect(OfficialCloudProvider.canonicalOrigin(forEndpoint: "https://api.minimaxi.com/v1")
        == "https://api.minimaxi.com")
}
