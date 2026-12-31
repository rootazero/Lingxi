mod config;
mod dbus;
mod state;
mod ui;

pub use ui::App;

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests;
