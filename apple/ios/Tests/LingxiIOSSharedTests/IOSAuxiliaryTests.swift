import Foundation
import LingxiDictionaryStorage
import Testing
@testable import LingxiIOSShared

struct IOSAuxiliaryTests {
    @Test func auxiliaryDefaultsMigrateWithoutEnablingTheFeature() throws {
        let config = IOSConfiguration()
        #expect(!config.auxiliaryCode.enabled)
        #expect(config.auxiliaryCode.trigger == ";")
        #expect(config.auxiliaryCode.keepEmpty)
        #expect(!config.auxiliaryCode.showAnnotations)
        var legacy = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
        legacy.removeValue(forKey: "auxiliaryCode")
        let decoded = try JSONDecoder().decode(IOSConfiguration.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(decoded.auxiliaryCode == config.auxiliaryCode)
        let changed = config.withAuxiliaryCode(.init(enabled: true, trigger: "/", showAnnotations: true,
            keepEmpty: false, customFileName: "catalog:imported-none-abcdef12",
            selectedTable: .init(origin: .imported, id: "imported-none-abcdef12"), wordRule: .firstLast))
        #expect(try JSONDecoder().decode(IOSConfiguration.self, from: JSONEncoder().encode(changed)) == changed)
    }

    @Test func managedTableSelectionCannotEscapeItsSharedDirectory() throws {
        let root = URL(fileURLWithPath: "/tmp/auxiliary-owner")
        func stored(_ name: String) -> AuxiliaryStoredSelection {
            IOSAuxiliarySettings(customFileName: name).storedSelection(sharedDirectory: root)
        }
        #expect(stored("../outside.tsv") == .invalidLegacyFile("../outside.tsv"))
        #expect(stored("/outside.tsv") == .invalidLegacyFile("/outside.tsv"))
        #expect(stored("..") == .invalidLegacyFile(".."))
        #expect(stored("owned.tsv") == .legacyFile(root.appendingPathComponent("auxiliary", isDirectory: true)
            .appendingPathComponent("owned.tsv"), .none))
        #expect(stored("catalog:imported-none-abcdef12")
            == .reference(.init(origin: .imported, id: "imported-none-abcdef12")))
        let library = AuxiliaryTableLibrary.configured(directory: root, access: .readOnly)
        #expect(try library.resolve(stored: stored("catalog:../outside")).item == nil)
        #expect(try library.resolve(stored: stored("../outside.tsv")).item == nil)
        #expect(IOSAuxiliarySettings(trigger: "aa").triggerByte == nil)
        #expect(IOSAuxiliarySettings(trigger: "a").triggerByte == nil)
        #expect(IOSAuxiliarySettings(trigger: "'").triggerByte == nil)
        #expect(IOSAuxiliarySettings(trigger: "/").triggerByte == 47)
    }

    @Test func metadataChangesOnlyTheDisplayAndSurvivesDisplayPinyinCopying() {
        let identity = IOSCandidateIdentity(sessionID: 4, generation: 19, absoluteIndex: 8)
        let candidate = IOSCandidate(text: "星河", keySpan: 6, kind: .word, source: .owned, flags: 0, identity: identity)
        let frame = IOSFrame(generation: 19, sessionID: 4,
            preedit: [.init(text: "xinghe", kind: .pending)], candidates: [candidate], windowStart: 8,
            commit: nil, hasMore: false, truncated: false, persistHint: 0, error: nil)
        let copied = frame.withAuxiliary(.init(enabled: true, available: true, active: true, trigger: ";", code: "ns"),
            annotations: ["ns"]).withDisplayPinyin("xinghe")
        #expect(copied.candidates[0].text == "星河")
        #expect(copied.candidates[0].keySpan == 6)
        #expect(copied.candidates[0].identity == identity)
        #expect(copied.candidates[0].displayText == "星河 [ns]")
        #expect(copied.markedText == "xinghe")
        #expect(copied.panelEchoText == "xinghe;ns")
        #expect(copied.commit == nil)
        #expect(copied.auxiliary.active)
    }
}
