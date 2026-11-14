/// Time is supplied by the host; these values do not read clocks or encode C structs.
public enum IOSInputEvent: Equatable, Sendable {
    case char(UInt8, nowMs: UInt64)
    case digit(UInt8, nowMs: UInt64)
    case selectPinyin(index: UInt32, generation: UInt64, sessionID: UInt64, nowMs: UInt64)
    case backspace(nowMs: UInt64)
    case space(nowMs: UInt64)
    case enter(nowMs: UInt64)
    case escape(nowMs: UInt64)
    case select(index: UInt32, nowMs: UInt64)
    case moveSelection(delta: Int16, nowMs: UInt64)
    case movePage(delta: Int16, nowMs: UInt64)
    case reset(nowMs: UInt64)
}
