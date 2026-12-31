//! L1 Track A 端到端 p99 夹具（2026-10-18 plan Task 2）。
//! 30 个独立满容量起点、3 轮、provider/scheduler 未启动；每轮打印 p50/p95/p99。
//! 运行：`cargo test -p engine --test l1_track_a_p99 -- --nocapture`
//! 预算：每个起点取三轮中最快的一次，这 30 个值的 p99 ≤ 5ms（`BUDGET_P99_NANOS`）。
//! 每轮只有 30 个样本，p99 就是最大值，共享机器卡顿一次就会超出；引擎真变慢时三轮都慢，
//! 仍会失败（2026-12-27 修订，原为任一轮 p99 超出即失败）。
//!
//! 不引入 learning 依赖、不伪造指标；同词典 + 同输入键序列下，三轮的引擎状态机完全一致。
#![allow(clippy::unwrap_used, clippy::expect_used)]
#![forbid(unsafe_code)]

use std::hint::black_box;
use std::time::Instant;

use engine::{
    Base, Dictionary, Engine, EngineConfig, Entry, InputScheme, KeyEvent, MAX_TEXT_BYTES,
    syllable_id,
};
use pinyin::{BuiltinDoublePinyin, DoublePinyinScheme};

const WARMUP: usize = 50;
const ROUNDS: usize = 3;
const SAMPLES_PER_ROUND: usize = 30;
const ENTRIES_PER_PINYIN: usize = 64;
const BUDGET_P99_NANOS: u128 = 5_000_000;

/// 30 个独立 QuanPin 单音节前缀。每个对应一个 64 候选的满容量 Frame。
/// 全部为合法音节（与 `pinyin::SYLLABLES` 对齐），可被 `parse_pinyin` 接受。
const PINYINS: [&str; SAMPLES_PER_ROUND] = [
    "ni", "wo", "de", "an", "lv", "da", "ya", "ye", "yu", "ai", "ao", "ou", "fu", "mu", "nu", "pu",
    "ru", "su", "tu", "wu", "xu", "hu", "lu", "qu", "gu", "ku", "ju", "cu", "du", "bu",
];

fn build_dictionary() -> Dictionary {
    let mut entries: Vec<Entry> = Vec::with_capacity(SAMPLES_PER_ROUND * ENTRIES_PER_PINYIN);
    for pinyin in &PINYINS {
        for i in 0..ENTRIES_PER_PINYIN {
            // 每条独立文本，落在 MAX_TEXT_BYTES 内；同音节、不同文本 = 同音词组。
            // 文本格式 `字<2字母音节><3位序号>`，最长 1+2+3 = 6 字节，远小于 255。
            assert!(
                1 + pinyin.len() + 3 <= MAX_TEXT_BYTES,
                "fixture text overruns MAX_TEXT_BYTES"
            );
            let text = format!("字{pinyin}{i:03}");
            // 权重从大到小，让前 64 在该音节下稳定进 Frame；不参与 p99 测量。
            let weight = u32::try_from(ENTRIES_PER_PINYIN - i).expect("weight fits u32");
            entries.push(Entry::new(&text, pinyin, weight).expect("fixture pinyin parses"));
        }
    }
    Dictionary::from_entries(entries).expect("homophones fixture dictionary builds")
}

fn build_engine(scheme: InputScheme) -> Engine {
    // 关简拼：让每个音节只匹配自己的 64 条词目，不被同声母的其它音节"借走"候选。
    // 夹具只验 L1 端到端 p99，不需要顺带测 jianpin/纠错/模糊的扩展开销。
    let mut config = EngineConfig::new(scheme);
    config.jianpin_enabled = false;
    config.correction_enabled = false;
    Engine::new(Base::from_dictionary(build_dictionary()), config)
}

fn percentile(sorted: &[u128], q: usize) -> u128 {
    debug_assert!(!sorted.is_empty());
    let idx = (sorted.len() * q).div_ceil(100).saturating_sub(1);
    sorted[idx]
}

fn encoded_syllable(scheme: &InputScheme, pinyin: &str) -> Vec<u8> {
    match scheme {
        InputScheme::QuanPin => pinyin.as_bytes().to_vec(),
        InputScheme::DoublePinyin(table) => {
            let id = syllable_id(pinyin).expect("fixture pinyin has an id");
            table
                .encode(id)
                .expect("fixture pinyin encodes in the registered scheme")
                .to_vec()
        }
        InputScheme::NineKey => panic!("this fixture does not encode NineKey"),
    }
}

fn reset_and_type(engine: &mut Engine, scheme: &InputScheme, pinyin: &str) {
    engine.reset();
    for key in encoded_syllable(scheme, pinyin) {
        black_box(engine.handle(KeyEvent::Char(key)));
    }
}

fn assert_full_capacity(engine: &mut Engine, scheme: &InputScheme) {
    for pinyin in &PINYINS {
        reset_and_type(engine, scheme, pinyin);
        let n = engine.candidates(0, usize::MAX).len();
        assert_eq!(
            n,
            ENTRIES_PER_PINYIN,
            "scheme `{}` pinyin `{pinyin}` should produce {ENTRIES_PER_PINYIN} candidates, got {n}",
            scheme.canonical_name().expect("fixture scheme has a name")
        );
    }
}

fn warmup(engine: &mut Engine, scheme: &InputScheme) {
    for i in 0..WARMUP {
        reset_and_type(engine, scheme, PINYINS[i % PINYINS.len()]);
    }
}

/// 返回值与 `PINYINS` 同序。
fn measure_round(engine: &mut Engine, scheme: &InputScheme) -> Vec<u128> {
    let mut timings = Vec::with_capacity(SAMPLES_PER_ROUND);
    for pinyin in &PINYINS {
        let keys = encoded_syllable(scheme, pinyin);
        assert_eq!(keys.len(), 2, "fixture syllables must encode to two keys");
        engine.reset();
        // 冷启动：输入第一键（准备），测量第二键（产出满容量 Frame）。
        black_box(engine.handle(KeyEvent::Char(keys[0])));
        let start = Instant::now();
        let _frame = black_box(engine.handle(KeyEvent::Char(keys[1])));
        timings.push(start.elapsed().as_nanos());
    }
    timings
}

fn quantiles(timings: &[u128]) -> [u128; 3] {
    let mut sorted = timings.to_vec();
    sorted.sort_unstable();
    [50, 95, 99].map(|q| percentile(&sorted, q))
}

/// 每个起点在各轮中最快的一次。
fn best_per_key(rounds: &[Vec<u128>]) -> Vec<u128> {
    (0..SAMPLES_PER_ROUND)
        .map(|key| rounds.iter().map(|round| round[key]).min().unwrap())
        .collect()
}

fn assert_within_budget(engine: &mut Engine, scheme: &InputScheme, label: &str) {
    let report = |round: &str, timings: &[u128]| {
        let [p50, p95, p99] = quantiles(timings);
        println!(
            "{label} round={round} samples={SAMPLES_PER_ROUND} \
             p50_ns={p50} p95_ns={p95} p99_ns={p99} budget_ns={BUDGET_P99_NANOS}"
        );
        p99
    };
    let mut rounds = Vec::with_capacity(ROUNDS);
    for round in 0..ROUNDS {
        let timings = measure_round(engine, scheme);
        report(&round.to_string(), &timings);
        rounds.push(timings);
    }
    let p99 = report("best", &best_per_key(&rounds));
    assert!(
        p99 <= BUDGET_P99_NANOS,
        "{label} p99 {p99}ns exceeded budget {BUDGET_P99_NANOS}ns in every round"
    );
}

#[test]
fn one_stall_is_ignored_but_a_key_that_is_always_slow_is_not() {
    const SLOW: u128 = BUDGET_P99_NANOS + 1;
    let p99 = |rounds: &[Vec<u128>]| quantiles(&best_per_key(rounds))[2];
    let mut rounds = vec![vec![1; SAMPLES_PER_ROUND]; ROUNDS];
    // 每轮各卡顿一次，但落在不同起点上。
    for (key, round) in rounds.iter_mut().enumerate() {
        round[key] = SLOW;
    }
    assert_eq!(p99(&rounds), 1);
    for round in &mut rounds {
        round[7] = SLOW;
    }
    assert_eq!(p99(&rounds), SLOW);
}

#[test]
fn l1_track_a_p99_under_5ms() {
    let scheme = InputScheme::QuanPin;
    let mut engine = build_engine(scheme.clone());
    assert_full_capacity(&mut engine, &scheme);
    warmup(&mut engine, &scheme);

    assert_within_budget(&mut engine, &scheme, "L1_TRACK_A_P99");
}

#[test]
fn shuangpin_matrix_uses_all_registered_schemes() {
    let names = BuiltinDoublePinyin::ALL.map(|which| which.canonical_name());
    assert_eq!(
        names,
        [
            "xiaohe",
            "ziranma",
            "microsoft",
            "sogou",
            "abc",
            "jiajia",
            "ziguang",
        ]
    );

    for which in BuiltinDoublePinyin::ALL {
        let scheme = InputScheme::DoublePinyin(
            DoublePinyinScheme::builtin(which).expect("registered scheme has a table"),
        );
        let mut engine = build_engine(scheme.clone());
        assert_full_capacity(&mut engine, &scheme);
        warmup(&mut engine, &scheme);

        assert_within_budget(
            &mut engine,
            &scheme,
            &format!("L1_SHUANGPIN_MATRIX scheme={}", which.canonical_name()),
        );
    }
}

#[test]
fn accepted_keys_stay_capped_at_48_during_stress_input() {
    let mut engine = build_engine(InputScheme::QuanPin);
    for _ in 0..48 {
        black_box(engine.handle(KeyEvent::Char(b'a')));
    }
    assert_eq!(engine.keys().len(), 48);
    black_box(engine.handle(KeyEvent::Char(b'a')));
    assert_eq!(engine.keys().len(), 48);
}

/// 健全性：30 个起点彼此独立 — 同一个引擎在两个不同音节之间 reset 后，
/// 第二个音节产出的候选数等于第一个音节产出的候选数；不共享状态。
#[test]
fn l1_track_a_p99_starting_points_are_independent() {
    let mut engine = build_engine(InputScheme::QuanPin);
    for pinyin_a in &PINYINS {
        engine.reset();
        let keys = pinyin_a.as_bytes();
        black_box(engine.handle(KeyEvent::Char(keys[0])));
        black_box(engine.handle(KeyEvent::Char(keys[1])));
        let n_a = engine.candidates(0, usize::MAX).len();

        for pinyin_b in &PINYINS {
            if pinyin_b == pinyin_a {
                continue;
            }
            engine.reset();
            let keys = pinyin_b.as_bytes();
            black_box(engine.handle(KeyEvent::Char(keys[0])));
            black_box(engine.handle(KeyEvent::Char(keys[1])));
            let n_b = engine.candidates(0, usize::MAX).len();
            assert_eq!(
                n_a, n_b,
                "starting point `{pinyin_a}` → {n_a} candidates leaks into `{pinyin_b}` → {n_b}"
            );
        }
    }
}
