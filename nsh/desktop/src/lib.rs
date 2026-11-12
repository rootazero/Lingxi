use nsh_core::prelude::*;

#[module]
struct Native;

#[module(flat)]
impl Native {
    /// Returns the desktop native contract version.
    pub fn contract_version() -> String {
        "1".to_owned()
    }
}

#[native_module("lingxi-desktop/native")]
fn native(registry: &mut Registry) {
    registry.module::<Native>();
}
