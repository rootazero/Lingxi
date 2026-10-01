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
