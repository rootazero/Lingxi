//! `bench-learning` 的真实 CLI 冒烟回归；耗时数字不参与断言。
#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::path::Path;
use std::process::Command;

const TABLES: [&str; 3] = ["words.tsv", "counts.tsv", "ngram.tsv"];

fn snapshot(dir: &Path) -> Vec<Vec<u8>> {
    TABLES
        .iter()
        .map(|name| std::fs::read(dir.join(name)).unwrap())
        .collect()
}

#[test]
fn bench_learning_runs_six_real_scenarios_from_independent_copies() {
    let tmp = tempfile::tempdir().unwrap();
    let dict = lingxi_engine::testkit::write_sample_lx(tmp.path());
    let learner = tmp.path().join("learner");
    std::fs::create_dir(&learner).unwrap();
    std::fs::write(
        learner.join("words.tsv"),
        "# lingxi-learning v1 tick=1000\nhao da\t豪大\t1000\n",
    )
    .unwrap();
    std::fs::write(
        learner.join("counts.tsv"),
        "# lingxi-learning v1 tick=1000\n豪大\t2\t1000\n",
    )
    .unwrap();
    std::fs::write(
        learner.join("ngram.tsv"),
        "# lingxi-learning v1 tick=1000\n<s>\t豪大\t1\n",
    )
    .unwrap();
    let before = snapshot(&learner);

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
        assert!(stdout.contains("churn_commits=4 words=5 "), "{stdout}");
        assert_eq!(
            snapshot(&learner),
            before,
            "input learner must stay byte identical"
        );
    }
}
