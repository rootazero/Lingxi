import CLingxiTrackA
import LingxiIOSShared

/// Non-OK calls never authorize consuming their out-frame (which may be the previous frame).
enum FFIStatus {
    static func requireSuccess(_ status: UInt32, stage: UInt32, detail: String = "") throws(IOSHostError) {
        guard status == Ok.rawValue else {
            throw .ffi(IOSFrameError(
                stage: stage, code: status, recoverable: status != Internal.rawValue,
                userVisible: true, detail: detail
            ))
        }
    }
}

/// C layout belongs here, not in the shared value module.
enum EventEncoder {
    static func encode(_ event: IOSInputEvent) throws(IOSHostError) -> LxEvent {
        var raw = LxEvent()
        raw.size = UInt32(MemoryLayout<LxEvent>.size)
        raw.version = UInt32(LX_ABI_VERSION)
        switch event {
        case let .char(byte, nowMs):
            guard (0x20...0x7E).contains(byte) else {
                throw .ffi(IOSFrameError(
                    stage: UInt32(LX_STAGE_EVENT), code: InvalidEvent.rawValue,
                    recoverable: true, userVisible: false, detail: ""
                ))
            }
            raw.kind = UInt32(LX_EV_CHAR)
            raw.arg0 = UInt64(byte)
            raw.now_ms = nowMs
        case let .digit(digit, nowMs):
            guard digit == 1 || (2...9).contains(Int(digit)) else {
                throw .ffi(IOSFrameError(
                    stage: UInt32(LX_STAGE_EVENT), code: InvalidEvent.rawValue,
                    recoverable: true, userVisible: false, detail: ""
                ))
            }
            raw.kind = UInt32(LX_EV_DIGIT)
            raw.arg0 = UInt64(digit)
            raw.now_ms = nowMs
        case let .selectPinyin(index, _, _, nowMs):
            raw.kind = UInt32(LX_EV_SELECT_PINYIN)
            raw.arg0 = UInt64(index)
            raw.now_ms = nowMs
        case let .select(index, nowMs):
            raw.kind = UInt32(LX_EV_SELECT)
            raw.arg0 = UInt64(index)
            raw.now_ms = nowMs
        case let .moveSelection(delta, nowMs):
            raw.kind = UInt32(LX_EV_MOVE_SELECTION)
            raw.arg1 = UInt64(bitPattern: Int64(delta))
            raw.now_ms = nowMs
        case let .movePage(delta, nowMs):
            raw.kind = UInt32(LX_EV_MOVE_PAGE)
            raw.arg1 = UInt64(bitPattern: Int64(delta))
            raw.now_ms = nowMs
        case let .backspace(nowMs):
            raw.kind = UInt32(LX_EV_BACKSPACE)
            raw.now_ms = nowMs
        case let .space(nowMs):
            raw.kind = UInt32(LX_EV_SPACE)
            raw.now_ms = nowMs
        case let .enter(nowMs):
            raw.kind = UInt32(LX_EV_ENTER)
            raw.now_ms = nowMs
        case let .escape(nowMs):
            raw.kind = UInt32(LX_EV_ESCAPE)
            raw.now_ms = nowMs
        case let .reset(nowMs):
            raw.kind = UInt32(LX_EV_RESET)
            raw.now_ms = nowMs
        }
        return raw
    }
}
