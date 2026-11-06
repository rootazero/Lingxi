import LingxiIOSRustBridge
import Testing

@Test("Rust bridge package target is constructible")
func rustBridgePackageTargetIsConstructible() {
    _ = LingxiIOSRustBridgeMarker().shared
}
