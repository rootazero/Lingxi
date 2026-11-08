import Foundation
import HostSupport
import XCTest

final class PortableConfigurationTests: XCTestCase {
    private var directory: URL!
    private var url: URL!
    private var store: LingxiConfigurationStore!

    override func setUpWithError() throws {
        directory = try ConfigTestSupport.makeTemporaryDirectory("PortableConfigurationTests")
        url = ConfigTestSupport.configURL(in: directory)
        store = LingxiConfigurationStore(fileURL: url)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func write(_ json: String) throws { try Data(json.utf8).write(to: url) }

    private func object() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    func testLegacyIOSConfigurationMigratesOnlyOnSave() throws {
        let legacy = #"{"schemaVersion":1,"scheme":"xiaohe","showPinyinInCandidates":true}"#
        try write(legacy)
        let loaded = try store.load()
        XCTAssertEqual(loaded.inputScheme, "xiaohe")
        XCTAssertTrue(loaded.showPinyinInCandidates)
        XCTAssertEqual(try Data(contentsOf: url), Data(legacy.utf8))
        try store.save(loaded)
        let json = try object()
        XCTAssertEqual(json["version"] as? Int, 1)
        XCTAssertEqual(json["inputScheme"] as? String, "xiaohe")
        XCTAssertNil(json["schemaVersion"])
        XCTAssertNil(json["scheme"])
    }

    func testCanonicalKeysTakePriorityOverInvalidLegacyAliases() throws {
        try write(#"{"version":1,"schemaVersion":99,"inputScheme":"xiaohe","scheme":false}"#)
        XCTAssertEqual(try store.load().inputScheme, "xiaohe")
    }

    func testUnknownSchemeAndNestedValuesSurviveUnrelatedSave() throws {
        try write(#"{"version":1,"inputScheme":"future-scheme","future":{"items":[1,null,"value"]},"futureNull":null}"#)
        var loaded = try store.load()
        XCTAssertEqual(loaded.inputScheme, "quanpin")
        loaded.showPinyinInCandidates = true
        try store.save(loaded)
        let json = try object()
        XCTAssertEqual(json["inputScheme"] as? String, "future-scheme")
        XCTAssertEqual(json["future"] as? NSDictionary, ["items": [1, NSNull(), "value"]] as NSDictionary)
        XCTAssertTrue(json["futureNull"] is NSNull)
        loaded.inputScheme = "xiaohe"
        try store.save(loaded)
        XCTAssertEqual(try object()["inputScheme"] as? String, "xiaohe")
    }

    func testClearingKeyAndRetiredFieldsDoesNotResurrectThemDuringMerge() throws {
        try write(#"{"version":1,"cloudApiKey":"reserved-test-value","continuationEnabled":true,"l2_association_enabled":true,"futureFlag":true}"#)
        var loaded = try store.load()
        loaded.cloudApiKey = nil
        try store.save(loaded)
        let json = try object()
        XCTAssertNil(json["cloudApiKey"])
        XCTAssertNil(json["continuationEnabled"])
        XCTAssertNil(json["l2_association_enabled"])
        XCTAssertEqual(json["futureFlag"] as? Bool, true)
        XCTAssertFalse(try store.load().l2AssociationEnabled)
    }

    func testFutureOrCorruptFilesCannotBeOverwritten() throws {
        for invalid in [#"{"version":99}"#, #"{"schemaVersion":99}"#,
                        #"{"version":1,"inputScheme":42}"#, "not json"] {
            try write(invalid)
            XCTAssertThrowsError(try store.load(), invalid)
            XCTAssertThrowsError(try store.save(.default), invalid)
            XCTAssertEqual(try Data(contentsOf: url), Data(invalid.utf8))
        }
    }

    func testSavedCredentialFileIsPrivate() throws {
        try store.save(.default)
        let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
    }
}
