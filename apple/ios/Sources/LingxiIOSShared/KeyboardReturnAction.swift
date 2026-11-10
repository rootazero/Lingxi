/// Platform-free action state consumed by the keyboard's later layout/rendering layer.
public enum KeyboardReturnAction: Equatable, Sendable {
    case `return`
    case search(enabled: Bool)
    case go(enabled: Bool)
    case unsupported
}
