#![allow(clippy::unwrap_used)]

use std::{fs, process::Command};

#[test]
fn wubi_build_rejects_bad_weights_without_overwriting_and_is_reproducible() {
    let dir = tempfile::tempdir().unwrap();
    let input = dir.path().join("wubi.tsv");
    let first = dir.path().join("first.lx");
    let second = dir.path().join("second.lx");
    let build = |output: &std::path::Path| {
        Command::new(env!("CARGO_BIN_EXE_lingxi"))
            .args(["wubi", "build", "--input"])
            .arg(&input)
            .arg("--output")
            .arg(output)
            .args(["--build-id", "42"])
            .output()
            .unwrap()
    };

    fs::write(&input, "工\ta\t10\n五笔\tggtt\t2\n").unwrap();
    let result = build(&first);
    assert!(result.status.success(), "{:?}", result);
    assert!(build(&second).status.success());
    let original = fs::read(&first).unwrap();
    assert_eq!(original, fs::read(&second).unwrap());
    assert_eq!(
        dict::wubi::Wubi86Table::open(&first).unwrap().exact("a")[0].text,
        "工"
    );

    for weight in ["-1", "4294967296", "1.2"] {
        fs::write(&input, format!("工\ta\t{weight}\n")).unwrap();
        let result = build(&first);
        assert!(!result.status.success(), "accepted weight {weight}");
        assert!(String::from_utf8_lossy(&result.stderr).contains("unsigned 32-bit weight"));
        assert_eq!(fs::read(&first).unwrap(), original);
    }
}
