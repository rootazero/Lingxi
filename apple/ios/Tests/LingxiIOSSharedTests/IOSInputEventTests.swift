import Foundation
import LingxiIOSShared
import Testing

@Test("Persisted schemes retain the frozen Rust codes")
func schemeCodes() throws {
    #expect(IOSInputScheme.quanpin.rawValue == 0)
    #expect(IOSInputScheme.xiaohe.rawValue == 1)
    #expect(try JSONDecoder().decode(IOSInputScheme.self, from: Data("1".utf8)) == .xiaohe)
    #expect(try JSONDecoder().decode(IOSInputScheme.self, from: Data("2".utf8)) == .ziranma)
    #expect(try JSONDecoder().decode(IOSInputScheme.self, from: Data("7".utf8)) == .ziguang)
}

@Test("Input event identity includes injected time and absolute selection")
func eventValues() {
    #expect(IOSInputEvent.select(index: 19, nowMs: 42) != .select(index: 0, nowMs: 42))
    #expect(IOSInputEvent.char(97, nowMs: 42) != .char(97, nowMs: 43))
    #expect(IOSInputEvent.movePage(delta: -1, nowMs: 42) == .movePage(delta: -1, nowMs: 42))
}
