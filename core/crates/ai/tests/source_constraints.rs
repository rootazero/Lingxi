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

fn contains_legacy_name(text: &str, name: &str) -> bool {
    if name == "ProviderKind" {
        text.split(|c: char| !c.is_alphanumeric() && c != '_')
            .any(|identifier| identifier == name)
    } else {
        text.contains(name)
    }
}

#[test]
fn legacy_provider_kind_matches_identifiers_only() {
    assert!(contains_legacy_name(
        "let kind: ProviderKind;",
        "ProviderKind"
    ));
    assert!(!contains_legacy_name(
        "TranslationProviderKind::Local",
        "ProviderKind"
    ));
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
                !contains_legacy_name(&text, name),
                "{} still mentions {name}",
                path.display()
            );
        }
    }
}

fn sanitize_rust_source(text: &str) -> String {
    let mut bytes = text.as_bytes().to_vec();
    let mut index = 0;
    let mut block_comment_depth = 0usize;

    fn blank(bytes: &mut [u8], start: usize, end: usize) {
        for byte in &mut bytes[start..end] {
            if *byte != b'\n' {
                *byte = b' ';
            }
        }
    }

    while index < bytes.len() {
        if block_comment_depth > 0 {
            if bytes[index..].starts_with(b"/*") {
                block_comment_depth += 1;
                blank(&mut bytes, index, index + 2);
                index += 2;
            } else if bytes[index..].starts_with(b"*/") {
                block_comment_depth -= 1;
                blank(&mut bytes, index, index + 2);
                index += 2;
            } else {
                blank(&mut bytes, index, index + 1);
                index += 1;
            }
            continue;
        }

        if bytes[index..].starts_with(b"//") {
            let start = index;
            while index < bytes.len() && bytes[index] != b'\n' {
                index += 1;
            }
            blank(&mut bytes, start, index);
            continue;
        }
        if bytes[index..].starts_with(b"/*") {
            block_comment_depth = 1;
            blank(&mut bytes, index, index + 2);
            index += 2;
            continue;
        }

        let raw_prefix = if bytes[index] == b'r' {
            let mut end = index + 1;
            while end < bytes.len() && bytes[end] == b'#' {
                end += 1;
            }
            (end < bytes.len() && bytes[end] == b'"').then_some(end - index - 1)
        } else {
            None
        };
        if let Some(hash_count) = raw_prefix {
            let start = index;
            let mut end = index + hash_count + 2;
            let mut closing = None;
            while end < bytes.len() {
                if bytes[end] == b'"' && bytes[end + 1..].starts_with(&vec![b'#'; hash_count]) {
                    closing = Some(end + hash_count + 1);
                    break;
                }
                end += 1;
            }
            let end = closing.unwrap_or(bytes.len());
            blank(&mut bytes, start, end);
            index = end;
            continue;
        }

        if bytes[index] == b'"' {
            let start = index;
            index += 1;
            while index < bytes.len() {
                if bytes[index] == b'\\' {
                    index = (index + 2).min(bytes.len());
                } else if bytes[index] == b'"' {
                    index += 1;
                    break;
                } else {
                    index += 1;
                }
            }
            blank(&mut bytes, start, index);
            continue;
        }

        index += 1;
    }

    String::from_utf8(bytes).expect("source is valid UTF-8")
}

fn lexical_tokens(text: &str) -> Vec<String> {
    let clean = sanitize_rust_source(text);
    let mut tokens = Vec::new();
    let mut index = 0;
    let bytes = clean.as_bytes();
    while index < bytes.len() {
        if bytes[index].is_ascii_alphanumeric() || bytes[index] == b'_' {
            let start = index;
            index += 1;
            while index < bytes.len()
                && (bytes[index].is_ascii_alphanumeric() || bytes[index] == b'_')
            {
                index += 1;
            }
            tokens.push(clean[start..index].to_string());
        } else if !bytes[index].is_ascii_whitespace() {
            tokens.push(String::from(bytes[index] as char));
            index += 1;
        } else {
            index += 1;
        }
    }
    tokens
}

fn has_scheduler_reexport(text: &str) -> bool {
    let tokens = lexical_tokens(text);
    let mut index = 0;
    while index + 1 < tokens.len() {
        if tokens[index] == "pub" && tokens[index + 1] == "use" {
            index += 2;
            while index < tokens.len() && tokens[index] != ";" {
                if tokens[index] == "Scheduler" {
                    return true;
                }
                index += 1;
            }
        }
        index += 1;
    }
    false
}

fn has_method_call(text: &str, method: &str) -> bool {
    let clean = sanitize_rust_source(text);
    let bytes = clean.as_bytes();
    let method = method.as_bytes();
    let mut index = 0;
    while index + method.len() <= bytes.len() {
        if bytes[index..].starts_with(method)
            && (index == 0 || !is_identifier_byte(bytes[index - 1]))
            && (index + method.len() == bytes.len()
                || !is_identifier_byte(bytes[index + method.len()]))
        {
            let mut before = index;
            while before > 0 && bytes[before - 1].is_ascii_whitespace() {
                before -= 1;
            }
            let mut after = index + method.len();
            while after < bytes.len() && bytes[after].is_ascii_whitespace() {
                after += 1;
            }
            if before > 0
                && bytes[before - 1] == b'.'
                && after < bytes.len()
                && bytes[after] == b'('
            {
                return true;
            }
        }
        index += 1;
    }
    false
}

const fn is_identifier_byte(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || byte == b'_'
}

fn has_forbidden_import(text: &str) -> bool {
    let tokens = lexical_tokens(text);
    let mut index = 0;
    while index < tokens.len() {
        if tokens[index] != "use" {
            index += 1;
            continue;
        }
        index += 1;
        if index < tokens.len() && tokens[index] == "self" {
            index += 1;
        }
        if index >= tokens.len() {
            break;
        }
        let root = tokens[index].as_str();
        if matches!(root, "tokio" | "rayon") {
            return true;
        }
        if root == "std" {
            index += 1;
            if index < tokens.len() && tokens[index] == ":" {
                index += 1;
                if index < tokens.len() && tokens[index] == ":" {
                    index += 1;
                    if index < tokens.len() && tokens[index] == "{" {
                        while index < tokens.len() && tokens[index] != ";" {
                            if tokens[index] == "time" || tokens[index] == "thread" {
                                return true;
                            }
                            index += 1;
                        }
                    } else if index < tokens.len()
                        && matches!(tokens[index].as_str(), "time" | "thread")
                    {
                        return true;
                    }
                }
            }
        }
        while index < tokens.len() && tokens[index] != ";" {
            index += 1;
        }
    }
    false
}

fn non_test_source_lines(text: &str) -> Vec<(usize, &str)> {
    let clean = sanitize_rust_source(text);
    let mut lines = Vec::new();
    let mut pending_test_item = false;
    let mut skipping_test_item = false;
    let mut test_item_body = false;
    let mut test_item_depth = 0usize;

    for ((line_number, line), clean_line) in text.lines().enumerate().zip(clean.lines()) {
        let trimmed = clean_line.trim();
        if skipping_test_item {
            let opens = clean_line.chars().filter(|&ch| ch == '{').count();
            let closes = clean_line.chars().filter(|&ch| ch == '}').count();
            if test_item_body {
                test_item_depth = test_item_depth.saturating_add(opens).saturating_sub(closes);
                if test_item_depth == 0 {
                    skipping_test_item = false;
                    test_item_body = false;
                }
            } else if opens > 0 {
                test_item_body = true;
                test_item_depth = opens.saturating_sub(closes);
                if test_item_depth == 0 {
                    skipping_test_item = false;
                    test_item_body = false;
                }
            } else if clean_line.contains(';') {
                skipping_test_item = false;
            }
            continue;
        }
        if pending_test_item {
            if trimmed.is_empty() || trimmed.starts_with('#') {
                continue;
            }
            pending_test_item = false;
            skipping_test_item = true;
            let opens = clean_line.chars().filter(|&ch| ch == '{').count();
            let closes = clean_line.chars().filter(|&ch| ch == '}').count();
            if opens > 0 {
                test_item_body = true;
                test_item_depth = opens.saturating_sub(closes);
                if test_item_depth == 0 {
                    skipping_test_item = false;
                    test_item_body = false;
                }
            } else if clean_line.contains(';') {
                skipping_test_item = false;
            }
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
    let leaked = has_scheduler_reexport(&text);
    assert!(
        !leaked,
        "{}: Scheduler must remain crate-private",
        path.display()
    );
}

#[test]
fn scheduler_reexport_scanner_handles_multiline_groups_and_boundaries() {
    assert!(has_scheduler_reexport(
        "pub use scheduler::{\n    Scheduler,\n    SchedulerConfig,\n};"
    ));
    assert!(!has_scheduler_reexport(
        "pub use scheduler::SchedulerConfig;"
    ));
    assert!(!has_scheduler_reexport(
        "pub use scheduler::SchedulerEffect;"
    ));
    assert!(!has_scheduler_reexport(
        "// pub use scheduler::{ Scheduler };\nlet text = \"pub use Scheduler\";"
    ));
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
        let filtered = non_test_source_lines(&text);
        let filtered_text = filtered
            .iter()
            .map(|(_, line)| *line)
            .collect::<Vec<_>>()
            .join("\n");
        assert!(
            !has_method_call(&filtered_text, "unwrap")
                && !has_method_call(&filtered_text, "expect"),
            "{}: non-test unwrap/expect",
            path.display()
        );
    }
}

#[test]
fn method_scanner_handles_whitespace_and_does_not_scan_test_items_as_production() {
    let source = r#"
#[cfg(test)]
mod tests {
    fn allowed() {
        value.unwrap();
    }
}
fn production() {
    value.expect
        ("production");
}
"#;
    let filtered = non_test_source_lines(source);
    let filtered_text = filtered
        .iter()
        .map(|(_, line)| *line)
        .collect::<Vec<_>>()
        .join("\n");
    assert!(has_method_call(&filtered_text, "expect"));
    assert!(!has_method_call(&filtered_text, "unwrap"));
    assert!(has_method_call("value . unwrap\n    ()", "unwrap"));
    assert!(!has_method_call(
        "let text = \"value.unwrap()\"; // value.expect()",
        "unwrap"
    ));
}

#[test]
fn no_std_time_or_tokio_imports_in_src() {
    for (path, text) in crate_sources() {
        if path
            .components()
            .any(|component| component.as_os_str() == "tests")
        {
            continue;
        }
        assert!(
            !has_forbidden_import(&text),
            "{}: forbidden import",
            path.display()
        );
    }
}

#[test]
fn forbidden_import_scanner_handles_grouped_imports_and_ignores_prose() {
    assert!(has_forbidden_import("use std::{time::Instant, thread};"));
    assert!(has_forbidden_import("use tokio::{runtime, time};"));
    assert!(has_forbidden_import("use rayon::{prelude::*, ThreadPool};"));
    assert!(!has_forbidden_import(
        "/// use tokio::{runtime, time};\nlet text = \"use std::{time::Instant, thread};\";"
    ));
}
