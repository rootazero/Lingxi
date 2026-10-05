#![allow(clippy::unwrap_used, clippy::expect_used)]
//! 开发标签必须对应可到达的真实引擎路径，而不只是数据里的字符串。
use lingxi_engine::{Base, Engine, EngineConfig, KeyEvent};
use lingxi_pinyin::{FuzzyMask, FuzzyRule};

#[test]
fn spelling_dev_tags_have_real_scored_paths() {
    let data = include_str!("../../../assets/eval/spelling-dev.tsv");
    let annotations: serde_json::Value = serde_json::from_str(include_str!(
        "../../../assets/eval/spelling-dev.readings.json"
    ))
    .unwrap();
    let rows = annotations["rows"].as_array().unwrap();
    for (columns, row) in data
        .lines()
        .filter(|l| !l.starts_with('#') && !l.is_empty())
        .map(|l| l.split('\t').collect::<Vec<_>>())
        .zip(rows)
    {
        let reading = row["syllables"]
            .as_array()
            .unwrap()
            .iter()
            .map(|s| s.as_str().unwrap())
            .collect::<Vec<_>>()
            .join(" ");
        let base = Base::from_tsv(&format!("{}\t{reading}\t100\n", columns[0])).unwrap();
        let mut config = EngineConfig::default();
        let tag = row["tags"][0].as_str().unwrap();
        config.correction_enabled = tag == "correction";
        if tag == "fuzzy" {
            let rules: &[FuzzyRule] = match columns[0] {
                "竹径" => &[FuzzyRule::ZZh],
                "春枝" => &[FuzzyRule::CCh],
                "山叶" => &[FuzzyRule::SSh],
                "林芽" => &[FuzzyRule::NL],
                "晴云" => &[FuzzyRule::InIng],
                "岸灯" => &[FuzzyRule::EnEng],
                other => panic!("unknown fuzzy sample {other}"),
            };
            config.fuzzy = rules
                .iter()
                .fold(FuzzyMask::NONE, |mask, &r| mask.with(r, true));
        }
        let mut engine = Engine::new(base, config);
        for key in columns[1].bytes() {
            engine.handle(KeyEvent::Char(key));
        }
        let explain = engine.explain();
        assert_eq!(
            explain
                .chosen
                .iter()
                .map(|arc| arc.text.as_str())
                .collect::<String>(),
            columns[0],
            "{columns:?}"
        );
        let actual: f32 = explain.chosen.iter().map(|arc| arc.spelling).sum();
        let expected = match tag {
            "abbrev" => -3.5,
            "partial" => -3.0,
            "correction" => -3.0,
            "fuzzy" => -1.4,
            other => panic!("unknown {other}"),
        };
        assert!(
            (actual - expected).abs() < 0.001,
            "{} {tag}: {actual} != {expected}",
            columns[0]
        );
    }
}
