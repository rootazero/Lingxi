#![cfg(windows)]

mod candidate;
mod candidate_layout;
mod candidate_popup;
mod candidate_view;
mod com;
mod composition;
mod dictionary;
mod dpi;
mod edit_session;
mod field;
mod keys;
mod l1;
mod language_bar;
mod offline;
mod runtime;
mod target;
mod transaction;

pub use com::{DllCanUnloadNow, DllGetClassObject, SERVICE_CLASS};

// Local diagnostic builds only. Never include input, typed text, or window titles.
#[cfg(feature = "local-diagnostic")]
fn trace(event: &str) {
    use std::io::Write;
    if let Some(path) = std::env::var_os("LINGXI_TSF_LOCAL_DIAGNOSTIC") {
        if let Ok(mut file) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(path)
        {
            let _ = writeln!(file, "{} {event}", std::process::id());
        }
    }
}

#[cfg(test)]
mod composition_tests;
#[cfg(test)]
mod dictionary_tests;
#[cfg(test)]
mod edit_session_tests;
#[cfg(test)]
mod field_tests;
#[cfg(test)]
mod keys_tests;
#[cfg(test)]
mod l1_tests;
#[cfg(test)]
mod target_tests;
#[cfg(test)]
mod transaction_tests;
