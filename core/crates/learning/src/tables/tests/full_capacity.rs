//! 显式运行的满容量验收；输入来自离线 synth-learning，不把真实词库内容放进固定件。
use super::*;
use std::path::PathBuf;

#[derive(Debug, Default)]
struct HighWater {
    delta: usize,
    delta_slots: usize,
    tombstones: usize,
    resident_active: usize,
    resident_slots: usize,
    resident_free: usize,
    tables: TableSizes,
}

impl HighWater {
    fn observe(&mut self, tables: &Tables, config: &LearnerConfig) {
        let (delta, delta_slots, tombstones) = tables.words.index_stats();
        let (active, slots, free) = tables.intern_stats();
        let sizes = tables.sizes();
        assert!(delta <= delta_slots && delta_slots <= config.max_user_words);
        assert!(tombstones <= config.max_user_words);
        assert_eq!(active + free, slots);
        // 每个源词/计数至多一个文本，每条转移至多三个；本轮上屏另可临时引入新词和句首。
        let resident_bound =
            config.max_user_words + config.max_counts + 3 * config.max_transitions + 2;
        assert!(slots <= resident_bound, "resident slots={slots}");
        assert!(sizes.user_words <= config.max_user_words);
        assert!(sizes.counts <= config.max_counts);
        assert!(sizes.ngrams <= config.max_transitions);
        self.delta = self.delta.max(delta);
        self.delta_slots = self.delta_slots.max(delta_slots);
        self.tombstones = self.tombstones.max(tombstones);
        self.resident_active = self.resident_active.max(active);
        self.resident_slots = self.resident_slots.max(slots);
        self.resident_free = self.resident_free.max(free);
        self.tables.user_words = self.tables.user_words.max(sizes.user_words);
        self.tables.counts = self.tables.counts.max(sizes.counts);
        self.tables.ngrams = self.tables.ngrams.max(sizes.ngrams);
    }
}

fn load_full_input(config: &LearnerConfig) -> Tables {
    let path = PathBuf::from(
        std::env::var_os("LINGXI_CAPACITY_INPUT")
            .expect("set LINGXI_CAPACITY_INPUT to the synth-learning directory"),
    );
    let expected_trigrams = std::env::var("LINGXI_CAPACITY_TRIGRAMS")
        .unwrap_or_else(|_| "40000".into())
        .parse::<usize>()
        .unwrap();
    let mut tables = Tables::default();
    let report = crate::tsv::read::load_into(&path, |row| tables.accept_load_row(row));
    assert_eq!(report, crate::LoadReport::default());
    assert_eq!(tables.finish_load(config), 0);
    assert_eq!(
        tables.sizes(),
        TableSizes {
            user_words: 20_000,
            counts: 50_000,
            ngrams: 100_000,
        }
    );
    assert_eq!(tables.ngram.trigrams().count(), expected_trigrams);
    assert_eq!(tables.words.dict().unwrap().len(), 20_000);
    assert_eq!(tables.words.index_stats(), (0, 0, 0));
    tables
}

fn check_texts(tables: &Tables, text: &str, syllables: &[u16], config: &LearnerConfig) {
    assert!(tables.user_words().unwrap().find(syllables, text).is_some());
    assert!(tables.ngram.trigrams().count() <= config.max_trigrams);
    assert!(
        tables
            .words
            .text_ids()
            .chain(tables.ngram.ids())
            .chain(tables.counts.iter().map(|(id, _)| id))
            .all(|id| tables.interner.text(id).is_some())
    );
}

#[test]
#[ignore = "full-capacity acceptance requires LINGXI_CAPACITY_INPUT; run with --ignored --nocapture"]
fn full_capacity_churn_records_index_and_resident_high_water() {
    let config = config();
    let mut tables = load_full_input(&config);
    let seed = std::env::var("LINGXI_CAPACITY_SEED")
        .unwrap_or_else(|_| "0".into())
        .parse::<usize>()
        .unwrap();
    let marker = ["新", "甲", "乙", "丙", "丁", "戊", "己", "庚"][seed % 8];
    let syllables = syl("ce liang xin ci");
    let mut high = HighWater::default();
    high.observe(&tables, &config);
    println!("seed={seed} commits=0 high={high:?}");
    for i in 1..=40_000 {
        let text = format!("测量{marker}词{}", i - 1);
        assert!(
            tables.interner.get(&text).is_none(),
            "must create a fresh text"
        );
        tables.apply(
            &Commit {
                segments: vec![seg(&text, true)],
                context: None,
                confirmed: None,
                joined: Some(JoinedWord {
                    text: text.clone(),
                    syllables: syllables.clone(),
                    exists: false,
                }),
            },
            &config,
        );
        high.observe(&tables, &config);
        if i % 1_000 == 0 {
            check_texts(&tables, &text, &syllables, &config);
            println!(
                "seed={seed} commits={i} index={:?} resident={:?} tables={:?} high={high:?}",
                tables.words.index_stats(),
                tables.intern_stats(),
                tables.sizes()
            );
        }
    }
    assert_eq!(
        high.delta, config.max_user_words,
        "exercise a full delta layer"
    );
    assert_eq!(high.delta_slots, config.max_user_words);
    assert_eq!(
        high.tombstones, config.max_user_words,
        "retire the entire original snapshot"
    );
    println!("full-capacity-high-water seed={seed} commits=40000 high={high:?}");
}

#[test]
#[ignore = "requires synthetic LINGXI_CAPACITY_INPUT; run release with --ignored --nocapture"]
fn dated_full_capacity_records_migration_and_warm_path_percentiles() {
    use std::hint::black_box;
    use std::time::Instant;

    let config = config();
    let mut tables = load_full_input(&config);
    let mut migrations = Vec::new();
    for trial in 0..7 {
        if trial > 0 {
            tables = load_full_input(&config);
        }
        let start = Instant::now();
        tables.set_day(0, config.heat_half_life);
        migrations.push(start.elapsed().as_nanos());
    }
    let id = tables.counts.iter().map(|(id, _)| id).min().unwrap();
    let text = tables.interner.text(id).unwrap().to_owned();
    let commit = Commit {
        segments: vec![seg(&text, false)],
        context: None,
        confirmed: None,
        joined: None,
    };
    let mut queries = Vec::new();
    let mut commits = Vec::new();
    let mut dates = Vec::new();
    for sample in 0..2200 {
        let start = Instant::now();
        black_box(tables.weight(&text, &config));
        let query = start.elapsed().as_nanos();
        let start = Instant::now();
        tables.apply(&commit, &config);
        let apply = start.elapsed().as_nanos();
        let start = Instant::now();
        tables.set_day(0, config.heat_half_life);
        let date = start.elapsed().as_nanos();
        if sample >= 200 {
            queries.push(query);
            commits.push(apply);
            dates.push(date);
        }
    }
    println!(
        "dated-full-capacity nanos p50/p95/p99 migration_samples=7 warm_samples=2000 migration={:?} query={:?} commit={:?} same_day={:?}",
        percentiles(migrations),
        percentiles(queries),
        percentiles(commits),
        percentiles(dates)
    );
    assert!(tables.sizes().counts <= config.max_counts);
    assert!(tables.ngram.len() <= config.max_transitions);
}

fn percentiles(mut observations: Vec<u128>) -> [u128; 3] {
    observations.sort_unstable();
    [50, 95, 99].map(|percent| observations[(observations.len() * percent).div_ceil(100) - 1])
}
