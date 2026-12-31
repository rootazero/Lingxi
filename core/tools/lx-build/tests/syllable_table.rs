#![allow(clippy::unwrap_used)]

use std::process::Command;

#[test]
fn exported_table_preserves_two_key_collisions_for_legacy_recovery() {
    let result = Command::new(env!("CARGO_BIN_EXE_lx-build"))
        .arg("syllable-table")
        .output()
        .unwrap();
    assert!(
        result.status.success(),
        "{}",
        String::from_utf8_lossy(&result.stderr)
    );
    let text = String::from_utf8(result.stdout).unwrap();
    assert_eq!(text.lines().count(), 414);
    assert!(text.lines().any(|line| line == "ni\tni"));
    assert!(text.lines().any(|line| line == "hao\thc"));
    assert!(text.lines().any(|line| line == "lo\tlo"));
    assert!(text.lines().any(|line| line == "luo\tlo"));
}

#[test]
fn exports_all_builtin_schemes_and_defaults_to_xiaohe() {
    let export = |args: &[&str]| {
        let result = Command::new(env!("CARGO_BIN_EXE_lx-build"))
            .arg("syllable-table")
            .args(args)
            .output()
            .unwrap();
        assert!(
            result.status.success(),
            "{}",
            String::from_utf8_lossy(&result.stderr)
        );
        String::from_utf8(result.stdout).unwrap()
    };
    for scheme in pinyin::BuiltinDoublePinyin::ALL {
        let table = export(&["--scheme", scheme.canonical_name()]);
        assert_eq!(table.lines().count(), 414);
        if scheme == pinyin::BuiltinDoublePinyin::Xiaohe {
            assert_eq!(table, export(&[]));
        }
        for (id, line) in table.lines().enumerate() {
            let (name, keys) = line.split_once('\t').unwrap();
            assert_eq!(name, pinyin::syllable::SYLLABLES[id]);
            assert_eq!(keys.as_bytes(), scheme.table().encode(id as u16).unwrap());
        }
    }
}

#[test]
fn rejects_unknown_scheme() {
    let result = Command::new(env!("CARGO_BIN_EXE_lx-build"))
        .args(["syllable-table", "--scheme", "unknown"])
        .output()
        .unwrap();
    assert!(!result.status.success());
    assert!(result.stdout.is_empty());
    assert!(String::from_utf8_lossy(&result.stderr).contains("unknown"));
}
