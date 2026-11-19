//! Test-only plaintext projection for one explicitly scoped literal-loopback endpoint.
//! Keeps production Cloud admission/encoding and the real WinHTTP owner unchanged.
//! This is protocol/lifecycle evidence, never authenticated TLS success evidence.
use super::LocalEndpoint;
use std::cell::RefCell;
thread_local! { static ENDPOINT: RefCell<Option<LocalEndpoint>> = const { RefCell::new(None) }; }
struct Restore(Option<LocalEndpoint>);
impl Drop for Restore {
    fn drop(&mut self) {
        ENDPOINT.with(|value| {
            value.replace(self.0.take());
        });
    }
}
pub(crate) fn with_cloud_loopback<T>(endpoint: &str, action: impl FnOnce() -> T) -> T {
    let parsed = LocalEndpoint::parse_cloud(endpoint).expect("synthetic HTTPS loopback endpoint");
    assert!(matches!(parsed.host.as_str(), "127.0.0.1" | "::1"));
    let _restore = Restore(ENDPOINT.with(|value| value.replace(Some(parsed))));
    action()
}
pub(super) fn project(mut endpoint: LocalEndpoint) -> LocalEndpoint {
    ENDPOINT.with(|value| {
        if value.borrow().as_ref() == Some(&endpoint)
            && matches!(endpoint.host.as_str(), "127.0.0.1" | "::1")
        {
            endpoint.secure = false;
        }
    });
    endpoint
}
