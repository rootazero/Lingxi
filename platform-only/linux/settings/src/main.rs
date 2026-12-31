//! Standalone settings process. Only the fcitx5 plugin persists configuration.

#[cfg(target_os = "linux")]
fn main() -> std::process::ExitCode {
    nsh_linux_app::run_rust(nsh_platform_linux::Root::of::<lingxi_settings::App>())
}

#[cfg(not(target_os = "linux"))]
fn main() -> std::process::ExitCode {
    eprintln!("The settings program of the Lingxi input method runs on Linux.");
    std::process::ExitCode::FAILURE
}
