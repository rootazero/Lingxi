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
