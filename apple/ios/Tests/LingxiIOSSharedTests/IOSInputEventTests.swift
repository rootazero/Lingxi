import Foundation
import LingxiIOSShared
import Testing

@Test("Persisted schemes retain the frozen Rust codes")
func schemeCodes() throws {
    #expect(IOSInputScheme.nineKey.rawValue == 8)
    #expect(IOSInputScheme.nineKey.protocolKey == "ninekey")
    #expect(IOSInputScheme(protocolKey: "ninekey") == .nineKey)
    #expect(try JSONDecoder().decode(IOSInputScheme.self, from: Data("1".utf8)) == .xiaohe)
    #expect(try JSONDecoder().decode(IOSInputScheme.self, from: Data("2".utf8)) == .ziranma)
    #expect(try JSONDecoder().decode(IOSInputScheme.self, from: Data("7".utf8)) == .ziguang)
}

@Test("Input event identity includes injected time and absolute selection")
func eventValues() {
    #expect(IOSInputEvent.digit(5, nowMs: 42) == .digit(5, nowMs: 42))
    #expect(IOSInputEvent.selectPinyin(index: 1, generation: 3, sessionID: 9, nowMs: 42) != .selectPinyin(index: 1, generation: 4, sessionID: 9, nowMs: 42))

    #expect(IOSInputEvent.char(97, nowMs: 42) != .char(97, nowMs: 43))
    #expect(IOSInputEvent.movePage(delta: -1, nowMs: 42) == .movePage(delta: -1, nowMs: 42))
}
