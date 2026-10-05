#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::fs;
use std::path::{Path, PathBuf};

fn rust_files(dir: &Path, out: &mut Vec<PathBuf>) {
    for entry in fs::read_dir(dir).unwrap() {
        let path = entry.unwrap().path();
        if path.is_dir() {
            rust_files(&path, out);
        } else if path.extension().is_some_and(|ext| ext == "rs") {
            out.push(path);
        }
    }
}

fn crate_sources() -> Vec<(PathBuf, String)> {
    let root = Path::new(env!("CARGO_MANIFEST_DIR"));
    let mut files = Vec::new();
    rust_files(&root.join("src"), &mut files);
    rust_files(&root.join("tests"), &mut files);
    files.sort();
    files
        .into_iter()
        .filter(|path| !path.ends_with("source_constraints.rs"))
        .map(|path| {
            let text = fs::read_to_string(&path).unwrap();
            (path, text)
        })
        .collect()
}

#[test]
fn numeric_constants_live_only_in_constants_rs() {
    for (path, text) in crate_sources() {
        if path.ends_with("constants.rs") || path.components().any(|c| c.as_os_str() == "tests") {
            continue;
        }
        for line in text.lines() {
            let line = line.trim_start();
            let is_const =
                line.starts_with("const ") || (line.contains(" const ") && line.contains(':'));
            let has_const_fn = line.contains("const ") && line.contains("fn ");
            let numeric =
                line.contains(": u64") || line.contains(": usize") || line.contains(": u32");
            assert!(
                !(is_const && !has_const_fn && numeric),
                "{}: {line}",
                path.display()
            );
        }
    }
}

#[test]
fn legacy_voice_and_speech_names_are_gone() {
    let banned = [
        "VoiceEvent",
        "VoicePhase",
        "SpeechProvider",
        "ProviderKind",
        "SessionOutput",
        "SessionState",
        "dispatch_session_at",
        "VoiceEventMissing",
        "VoiceSessionNotFound",
        "VoiceCommittedPrefixRegression",
        "SchedulerEffect::Preview",
    ];
    for (path, text) in crate_sources() {
        for name in banned {
            assert!(
                !text.contains(name),
                "{} still mentions {name}",
                path.display()
            );
        }
    }
}

fn non_test_source_lines(text: &str) -> Vec<(usize, &str)> {
    let mut lines = Vec::new();
    let mut pending_test_item = false;
    let mut test_item_depth = 0usize;

    for (line_number, line) in text.lines().enumerate() {
        let trimmed = line.trim();
        if test_item_depth > 0 {
            let opens = line.chars().filter(|&ch| ch == '{').count();
            let closes = line.chars().filter(|&ch| ch == '}').count();
            test_item_depth = test_item_depth.saturating_add(opens).saturating_sub(closes);
            continue;
        }
        if pending_test_item {
            if trimmed.is_empty() || trimmed.starts_with("//") {
                continue;
            }
            pending_test_item = false;
            let opens = line.chars().filter(|&ch| ch == '{').count();
            let closes = line.chars().filter(|&ch| ch == '}').count();
            test_item_depth = opens.saturating_sub(closes);
            continue;
        }
        if trimmed == "#[cfg(test)]" {
            pending_test_item = true;
            continue;
        }
        lines.push((line_number + 1, line));
    }
    lines
}

#[test]
fn scheduler_is_not_reexported_from_lib() {
    let (path, text) = crate_sources()
        .into_iter()
        .find(|(path, _)| path.ends_with("lib.rs"))
        .expect("lib.rs must exist");
    let leaked = text.lines().any(|line| {
        let tokens =
            line.split(|character: char| !character.is_ascii_alphanumeric() && character != '_');
        line.contains("pub use") && tokens.into_iter().any(|token| token == "Scheduler")
    });
    assert!(
        !leaked,
        "{}: Scheduler must remain crate-private",
        path.display()
    );
}

#[test]
fn no_todo_tbd_or_continue_placeholders_in_src() {
    for (path, text) in crate_sources() {
        if path
            .components()
            .any(|component| component.as_os_str() == "tests")
        {
            continue;
        }
        for (line, content) in text.lines().enumerate() {
            let trimmed = content.trim();
            assert!(
                !trimmed.starts_with("todo!()")
                    && !trimmed.contains("// TODO")
                    && !trimmed.contains("// TBD")
                    && !trimmed.contains("// CONTINUE"),
                "{}:{}: source placeholder",
                path.display(),
                line + 1
            );
        }
    }
}

#[test]
fn no_unwrap_or_expect_in_non_test_src() {
    for (path, text) in crate_sources() {
        if path
            .components()
            .any(|component| component.as_os_str() == "tests")
        {
            continue;
        }
        for (line_number, content) in non_test_source_lines(&text) {
            let trimmed = content.trim_start();
            if trimmed.starts_with("//") {
                continue;
            }
            assert!(
                !content.contains(".unwrap()") && !content.contains(".expect("),
                "{}:{}: non-test unwrap/expect",
                path.display(),
                line_number
            );
        }
    }
}

#[test]
fn no_std_time_or_tokio_imports_in_src() {
    let banned = [
        "std::time::",
        "std::thread",
        "tokio::",
        "use tokio",
        "rayon::",
        "use rayon",
    ];
    for (path, text) in crate_sources() {
        if path
            .components()
            .any(|component| component.as_os_str() == "tests")
        {
            continue;
        }
        for name in banned {
            let found = text.lines().any(|line| {
                let trimmed = line.trim_start();
                !trimmed.starts_with("//") && !trimmed.starts_with("//!") && line.contains(name)
            });
            assert!(!found, "{}: forbidden {name}", path.display());
        }
    }
}
