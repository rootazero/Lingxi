// Only the Linux build links the audio library; other hosts compile the platform-neutral
// protocol, session and hotword logic so their tests run everywhere.
fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("linux") {
        return;
    }
    pkg_config::Config::new()
        .probe("libpulse-simple")
        .unwrap_or_else(|error| {
            panic!("libpulse-dev (pkg-config libpulse-simple) is required: {error}")
        });
}
