//! `bench-learning` 的真实 CLI 冒烟回归；耗时数字不参与断言。
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::path::Path;
use std::process::Command;

const TABLES: [&str; 4] = ["words.tsv", "counts.tsv", "ngram.tsv", "expressions-v1.tsv"];

fn snapshot(dir: &Path) -> Vec<Option<Vec<u8>>> {
    TABLES
        .iter()
        .map(|name| match std::fs::read(dir.join(name)) {
            Ok(bytes) => Some(bytes),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => None,
            Err(error) => panic!("cannot snapshot {name}: {error}"),
        })
        .collect()
}

#[test]
fn bench_learning_runs_six_real_scenarios_from_independent_copies() {
    let tmp = tempfile::tempdir().unwrap();
    let dict = engine::testkit::write_sample_lx(tmp.path());
    let learner = tmp.path().join("learner");
    std::fs::create_dir(&learner).unwrap();
    std::fs::write(
        learner.join("words.tsv"),
        "# learning v1 tick=1000\nhao da\t豪大\t1000\n",
    )
    .unwrap();
    std::fs::write(
        learner.join("counts.tsv"),
        "# learning v1 tick=1000\n豪大\t2\t1000\n",
    )
    .unwrap();
    std::fs::write(
        learner.join("ngram.tsv"),
        "# learning v1 tick=1000\n<s>\t豪大\t1\n",
    )
    .unwrap();
    std::fs::write(
        learner.join("expressions-v1.tsv"),
        "# learning v1 tick=1000\nhao hao\t好好\t3\t999\n",
    )
    .unwrap();
    let before = snapshot(&learner);

    let unsupported = Command::new(env!("CARGO_BIN_EXE_lingxi"))
        .args([
            "bench-learning",
            "--dict",
            dict.to_str().unwrap(),
            "--learner",
            learner.to_str().unwrap(),
            "--scheme",
            "ninekey",
        ])
        .output()
        .unwrap();
    assert!(!unsupported.status.success());
    let stderr = String::from_utf8(unsupported.stderr).unwrap();
    assert!(stderr.contains("invalid value 'ninekey'"), "{stderr}");
    assert!(
        stderr.contains("possible values: quanpin, xiaohe"),
        "{stderr}"
    );
    assert_eq!(snapshot(&learner), before);

    for scheme in ["quanpin", "xiaohe"] {
        let report = tmp.path().join(format!("{scheme}.txt"));
        let output = Command::new(env!("CARGO_BIN_EXE_lingxi"))
            .args([
                "bench-learning",
                "--dict",
                dict.to_str().unwrap(),
                "--learner",
                learner.to_str().unwrap(),
                "--scheme",
                scheme,
                "--seed",
                "7",
                "--trials",
                "2",
                "--rounds",
                "1",
                "--churn-commits",
                "4",
                "--report",
                report.to_str().unwrap(),
            ])
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{}: {}",
            scheme,
            String::from_utf8_lossy(&output.stderr)
        );
        let stdout = String::from_utf8(output.stdout).unwrap();
        assert_eq!(std::fs::read_to_string(report).unwrap(), stdout);
        for scenario in [
            "ordinary_key",
            "ordinary_space",
            "new_word",
            "first_overflow",
            "hidden_revive",
            "maintain",
        ] {
            assert!(stdout.contains(&format!("scenario={scenario}")), "{stdout}");
            let trials: Vec<_> = stdout
                .lines()
                .filter(|line| line.starts_with(&format!("scenario={scenario} round=1 trial=")))
                .collect();
            assert_eq!(trials.len(), 2, "{stdout}");
            assert!(
                trials
                    .iter()
                    .all(|line| line.contains("start_words=1 start_counts=1 start_ngrams=1")),
                "{stdout}"
            );
            for line in &trials {
                let words = line
                    .split_whitespace()
                    .find_map(|part| part.strip_prefix("words="))
                    .unwrap();
                assert_eq!(
                    words,
                    if matches!(scenario, "hidden_revive" | "maintain") {
                        "2"
                    } else {
                        "1"
                    },
                    "confirmed expressions must not grow the legacy words source: {line}"
                );
                if scenario == "hidden_revive" {
                    assert!(
                        line.contains("legacy_hidden=true confirmed_retained=true"),
                        "{line}"
                    );
                }
            }
        }
        for line in stdout
            .lines()
            .filter(|line| line.starts_with("scenario=ordinary_space ") && line.contains(" trial="))
        {
            let field = |name: &str| {
                line.split_whitespace()
                    .find_map(|part| part.strip_prefix(name))
                    .unwrap()
            };
            assert_eq!(field("prepared_words="), field("words="), "{line}");
            assert_eq!(field("prepared_counts="), field("counts="), "{line}");
            assert_eq!(field("prepared_ngrams="), field("ngrams="), "{line}");
            assert_eq!(
                field("prepared_counts="),
                "2",
                "preparation learned the ordinary word"
            );
            assert_eq!(
                field("prepared_ngrams="),
                "2",
                "preparation learned its sentence-start transition"
            );
        }
        assert!(stdout.contains("full_capacity=false"), "{stdout}");
        assert!(stdout.contains("round=1 trial=1"), "{stdout}");
        assert!(stdout.contains("round=1 trial=2"), "{stdout}");
        assert!(stdout.contains("new_word_visible=true"), "{stdout}");
        assert!(stdout.contains("churn_commits=4 words=1 "), "{stdout}");
        assert_eq!(
            snapshot(&learner),
            before,
            "input learner must stay byte identical"
        );
    }
}
