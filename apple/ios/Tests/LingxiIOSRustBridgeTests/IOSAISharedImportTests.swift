import Testing
import LingxiAIShared

@Test func sharedL2WireIsAvailableWithoutMacOSModules() {
    var writer = AIL2WireResultWriter()
    writer.appendTopLevelPrefix()
    #expect(writer.bytes == [4, 0, 0, 0, 5, 0, 0, 0])
    #expect((try? CloudEndpoint("https://api.minimaxi.com/v1").origin)
        == "https://api.minimaxi.com")
}
