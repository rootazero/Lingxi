#![cfg(windows)]

// Diagnostic sites accept static labels only. Never format COM error messages or host data.
macro_rules! diagnosed {
    ($label:literal, $result:expr) => {{
        let result = $result;
        #[cfg(feature = "local-diagnostic")]
        if let Err(error) = &result {
            crate::trace(&format!(concat!($label, " hr={:08x}"), error.code().0));
        }
        result
    }};
}

macro_rules! diagnostic {
    ($event:literal) => {
        #[cfg(feature = "local-diagnostic")]
        crate::trace($event)
    };
    ($event:literal, $status:expr) => {
        #[cfg(feature = "local-diagnostic")]
        crate::trace(&format!(concat!($event, " hr={:08x}"), ($status).0))
    };
}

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

#[cfg(all(test, feature = "local-diagnostic"))]
thread_local! {
    static EVENTS: std::cell::RefCell<Vec<String>> = const { std::cell::RefCell::new(Vec::new()) };
}

// Local diagnostic builds only. Never include input, typed text, or window titles.
#[cfg(feature = "local-diagnostic")]
fn trace(event: &str) {
    #[cfg(test)]
    EVENTS.with_borrow_mut(|events| events.push(event.to_owned()));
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

// Restoring a minimized settings test window changes the foreground HWND.
// Keep that operation out of tests which lease the current foreground window.
#[cfg(test)]
static TEST_FOREGROUND: std::sync::RwLock<()> = std::sync::RwLock::new(());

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
