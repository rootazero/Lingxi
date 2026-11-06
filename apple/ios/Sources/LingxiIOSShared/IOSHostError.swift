/// Rust's non-sensitive frame error, copied before the next handle call.
public struct IOSFrameError: Equatable, Sendable {
    public let stage: UInt32
    public let code: UInt32
    public let recoverable: Bool
    public let userVisible: Bool
    public let detail: String

    public init(stage: UInt32, code: UInt32, recoverable: Bool, userVisible: Bool, detail: String) {
        self.stage = stage
        self.code = code
        self.recoverable = recoverable
        self.userVisible = userVisible
        self.detail = detail
    }
}

public enum IOSHostError: Error, Equatable, Sendable {
    case invalidConfiguration(String)
    case invalidFrame(String)
    case ffi(IOSFrameError)
    case destroyed
}
