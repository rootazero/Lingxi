//! `bench-learning`：真实引擎按键路径的离线基准。准备、复制和文件 I/O 均在计时区间外。
use std::cell::Cell;
use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::time::{Duration, Instant};

use clap::Args;
use engine::lexicon::is_user;
use engine::{
    Base, Commit, Engine, EngineConfig, InputScheme, KeyEvent, LearnError, Learner,
    MaintainOutcome, TextRef, UserLexicon, syllable,
};
use learning::{FileLearner, LearnerConfig, TableSizes};

use super::CommandResult;

const TABLE_FILES: [&str; 3] = ["words.tsv", "counts.tsv", "ngram.tsv"];
const CHECK_EVERY: usize = 1_000;
const RADIX: usize = 16;

#[derive(Args)]
pub struct Options {
    /// 词库 .lx
    #[arg(long)]
    pub dict: PathBuf,
    /// `synth-learning` 生成的学习目录；原文件不写入
    #[arg(long)]
    pub learner: PathBuf,
    /// quanpin 或 xiaohe
    #[arg(long, default_value = "quanpin", value_parser = ["quanpin", "xiaohe"])]
    pub scheme: String,
    /// 长跑词序的固定种子
    #[arg(long, default_value_t = 1)]
    pub seed: u64,
    /// 每场景每轮的独立起点数
    #[arg(long, default_value_t = 30)]
    pub trials: usize,
    /// 独立轮数
    #[arg(long, default_value_t = 3)]
    pub rounds: usize,
    /// 无 `maintain`、无 `persist` 的连续建词次数
    #[arg(long, default_value_t = 40_000)]
    pub churn_commits: usize,
    /// 可选文本报告路径
    #[arg(long)]
    pub report: Option<PathBuf>,
}

#[derive(Clone)]
struct Part {
    text: String,
    syllable: u16,
    keys: Vec<u8>,
}

impl Part {
    fn joined(a: &Part, b: &Part) -> String {
        format!("{}{}", a.text, b.text)
    }
}

#[derive(Clone, Copy)]
enum Scenario {
    OrdinaryKey,
    OrdinarySpace,
    NewWord,
    FirstOverflow,
    HiddenRevive,
    Maintain,
}

impl Scenario {
    const ALL: [Scenario; 6] = [
        Scenario::OrdinaryKey,
        Scenario::OrdinarySpace,
        Scenario::NewWord,
        Scenario::FirstOverflow,
        Scenario::HiddenRevive,
        Scenario::Maintain,
    ];

    fn name(self) -> &'static str {
        match self {
            Scenario::OrdinaryKey => "ordinary_key",
            Scenario::OrdinarySpace => "ordinary_space",
            Scenario::NewWord => "new_word",
            Scenario::FirstOverflow => "first_overflow",
            Scenario::HiddenRevive => "hidden_revive",
            Scenario::Maintain => "maintain",
        }
    }
}

/// 引擎拥有 learner，CLI 通过共享的小型计数快照读取每次上屏后的源表大小。
struct MeasuredLearner {
    inner: FileLearner,
    sizes: Rc<Cell<TableSizes>>,
    capture_sizes: Rc<Cell<bool>>,
}

impl Learner for MeasuredLearner {
    fn personal_expressions(&self, syllables: &[u16]) -> Vec<engine::PersonalExpression> {
        self.inner.personal_expressions(syllables)
    }

    fn ordered_personal_expressions(
        &self,
        syllables: &[u16],
    ) -> Vec<(u64, engine::PersonalExpression)> {
        self.inner.ordered_personal_expressions(syllables)
    }

    fn on_expression_commit(
        &mut self,
        commit: &Commit,
        has_base: &dyn Fn(&engine::PersonalExpression) -> bool,
    ) {
        self.inner.on_expression_commit(commit, has_base);
    }

    fn user_words(&self) -> Option<&dyn UserLexicon> {
        if self.capture_sizes.get() {
            self.sizes.set(self.inner.table_sizes());
        }
        self.inner.user_words()
    }

    fn user_words_epoch(&self) -> u32 {
        self.inner.user_words_epoch()
    }

    fn weight(&self, text: &str) -> f32 {
        self.inner.weight(text)
    }

    fn personal_log_prob(&self, context: &[&str], word: &str) -> Option<(f32, f32)> {
        self.inner.personal_log_prob(context, word)
    }

    fn on_commit(&mut self, commit: &Commit) {
        self.inner.on_commit(commit);
    }

    fn on_ordinary_commit(&mut self, commit: &Commit) {
        self.inner.on_ordinary_commit(commit);
    }

    fn persist_hint(&self) -> bool {
        self.inner.persist_hint()
    }

    fn persist(&mut self) -> Result<(), LearnError> {
        self.inner.persist()
    }

    fn rebuild_if_pending(&mut self) {
        self.inner.rebuild_if_pending();
    }

    fn maintain(&mut self) -> Result<bool, LearnError> {
        self.inner.maintain()
    }
}

struct Trial {
    _copy: tempfile::TempDir,
    engine: Engine,
    sizes: Rc<Cell<TableSizes>>,
    capture_sizes: Rc<Cell<bool>>,
    start: TableSizes,
    ordinary_prepared: Option<TableSizes>,
}

impl Trial {
    /// 只在计时结束后取一次表大小；`reset` 会重建空词图并查询 learner 视图。
    fn refresh_sizes(&mut self) {
        self.capture_sizes.set(true);
        self.engine.reset();
        self.capture_sizes.set(false);
    }
}

fn copy_tables(from: &Path) -> Result<tempfile::TempDir, Box<dyn std::error::Error>> {
    let copy = tempfile::tempdir()?;
    for name in TABLE_FILES {
        std::fs::copy(from.join(name), copy.path().join(name))?;
    }
    match std::fs::copy(
        from.join("expressions-v1.tsv"),
        copy.path().join("expressions-v1.tsv"),
    ) {
        Ok(_) => {}
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
        Err(error) => return Err(error.into()),
    }
    Ok(copy)
}

fn trial(
    options: &Options,
    scheme: &InputScheme,
    config: LearnerConfig,
    legacy: Option<(&Part, &Part)>,
) -> Result<Trial, Box<dyn std::error::Error>> {
    let copy = copy_tables(&options.learner)?;
    let mut learner = FileLearner::open(copy.path(), config);
    if learner.load_report() != &learning::LoadReport::default() {
        return Err(format!(
            "learning input did not load cleanly: {:?}",
            learner.load_report()
        )
        .into());
    }
    let start = learner.table_sizes();
    // Prepare a historical pre-confirmation commit through the real learner, outside timing.
    if let Some((a, b)) = legacy {
        learner.on_commit(&Commit {
            segments: [a, b]
                .map(|part| engine::CommittedSegment {
                    text: part.text.clone(),
                    syllables: vec![part.syllable],
                    source: engine::SegmentSource::Sentence,
                    selected: true,
                })
                .to_vec(),
            context: None,
            joined: Some(engine::JoinedWord {
                text: Part::joined(a, b),
                syllables: vec![a.syllable, b.syllable],
                exists: false,
            }),
            confirmed: None,
        });
    }
    let sizes = Rc::new(Cell::new(start));
    let capture_sizes = Rc::new(Cell::new(false));
    let engine = Engine::new(
        Base::open(&options.dict)?,
        EngineConfig::new(scheme.clone()),
    )
    .with_learner(Box::new(MeasuredLearner {
        inner: learner,
        sizes: sizes.clone(),
        capture_sizes: capture_sizes.clone(),
    }));
    Ok(Trial {
        _copy: copy,
        engine,
        sizes,
        capture_sizes,
        start,
        ordinary_prepared: None,
    })
}

fn parts(base: &Base, scheme: &InputScheme) -> Result<Vec<Part>, Box<dyn std::error::Error>> {
    if matches!(scheme, InputScheme::NineKey) {
        return Err("bench-learning does not support ninekey".into());
    }
    let mut found = Vec::new();
    for entry in base.dict.entries() {
        if entry.text.chars().count() != 1 {
            continue;
        }
        let Some(key) = base.dict.key_of(entry.id) else {
            continue;
        };
        let [id] = key.as_slice() else {
            continue;
        };
        let keys = match &scheme {
            InputScheme::QuanPin => syllable(*id).map(|s| s.as_bytes().to_vec()),
            InputScheme::DoublePinyin(layout) => layout.encode(*id).map(|pair| pair.to_vec()),
            InputScheme::NineKey => None,
        };
        if let Some(keys) = keys {
            found.push(Part {
                text: entry.text.to_string(),
                syllable: *id,
                keys,
            });
        }
    }
    found.sort_by(|a, b| a.text.cmp(&b.text).then(a.syllable.cmp(&b.syllable)));
    found.dedup_by(|a, b| a.text == b.text);
    if found.len() < RADIX {
        return Err(format!("dictionary needs at least {RADIX} single-character entries").into());
    }
    found.truncate(RADIX);
    Ok(found)
}

fn target(
    probe: &mut Engine,
    base: &Base,
    learner: &FileLearner,
    symbols: &[Part],
    excluded: Option<&str>,
) -> Result<(Part, Part), Box<dyn std::error::Error>> {
    for a in symbols {
        for b in symbols {
            let text = Part::joined(a, b);
            let key = [a.syllable, b.syllable];
            if excluded != Some(text.as_str())
                && base.dict.find(&key, &text).is_none()
                && learner
                    .user_words()
                    .is_none_or(|book| book.find(&key, &text).is_none())
            {
                // A composed sentence already owns its identity. Choose a genuinely new
                // expression so this benchmark still tests private recall after admission.
                probe.reset();
                type_keys(probe, &a.keys);
                type_keys(probe, &b.keys);
                if selection(probe, &text).is_err() {
                    return Ok((a.clone(), b.clone()));
                }
            }
        }
    }
    Err("no fresh two-part word in dictionary and learner".into())
}

fn type_keys(engine: &mut Engine, keys: &[u8]) {
    for &key in keys {
        engine.handle(KeyEvent::Char(key));
    }
}

fn selection(engine: &Engine, text: &str) -> Result<u32, Box<dyn std::error::Error>> {
    let candidates = engine.candidates(0, usize::MAX);
    let index = candidates
        .iter()
        .position(|c| engine.resolve(&c.text) == text)
        .ok_or_else(|| format!("candidate `{text}` unavailable for {:?}", engine.keys()))?;
    Ok(u32::try_from(index)?)
}

fn prepare_join(
    engine: &mut Engine,
    a: &Part,
    b: &Part,
) -> Result<u32, Box<dyn std::error::Error>> {
    engine.reset();
    type_keys(engine, &a.keys);
    type_keys(engine, &b.keys);
    let first = selection(engine, &a.text)?;
    let frame = engine
        .handle_with_selection_intent(KeyEvent::Select(first), engine::SelectionIntent::Explicit);
    if frame.commit.is_some() {
        return Err("first segment committed the whole composition".into());
    }
    selection(engine, &b.text)
}

fn finish_join(
    engine: &mut Engine,
    index: u32,
    expected: &str,
) -> Result<Duration, Box<dyn std::error::Error>> {
    let start = Instant::now();
    let frame = engine
        .handle_with_selection_intent(KeyEvent::Select(index), engine::SelectionIntent::Explicit);
    let elapsed = start.elapsed();
    if frame.commit.as_deref() != Some(expected) {
        return Err(format!("joined commit was {:?}, expected {expected}", frame.commit).into());
    }
    Ok(elapsed)
}

fn visible(engine: &mut Engine, a: &Part, b: &Part, personal: bool) -> bool {
    engine.reset();
    type_keys(engine, &a.keys);
    type_keys(engine, &b.keys);
    let text = Part::joined(a, b);
    let found = engine.candidates(0, usize::MAX).iter().any(|candidate| {
        (if personal {
            matches!(
                candidate.kind,
                engine::CandidateKind::PersonalExpression { .. }
            )
        } else {
            matches!(candidate.text, TextRef::Static { word_id } if is_user(word_id))
        }) && engine.resolve(&candidate.text) == text
    });
    engine.handle(KeyEvent::Escape);
    found
}

/// 先学习同一普通词及句首转移，让首次计数/转移越限留在准备阶段。
fn prepare_ordinary_space(
    trial: &mut Trial,
    part: &Part,
) -> Result<String, Box<dyn std::error::Error>> {
    type_keys(&mut trial.engine, &part.keys);
    let committed = trial
        .engine
        .handle(KeyEvent::Space)
        .commit
        .ok_or("ordinary preparation did not commit")?;
    trial.refresh_sizes(); // 同时 reset，恢复相同句首上下文。
    trial.ordinary_prepared = Some(trial.sizes.get());
    type_keys(&mut trial.engine, &part.keys);
    Ok(committed)
}

fn measure(
    scenario: Scenario,
    trial: &mut Trial,
    a: &Part,
    b: &Part,
    c: &Part,
    d: &Part,
) -> Result<(Duration, bool), Box<dyn std::error::Error>> {
    let ordinary = if matches!(scenario, Scenario::OrdinarySpace) {
        Some(prepare_ordinary_space(trial, a)?)
    } else {
        None
    };
    let engine = &mut trial.engine;
    let expected = Part::joined(a, b);
    match scenario {
        Scenario::OrdinaryKey => {
            let start = Instant::now();
            engine.handle(KeyEvent::Char(a.keys[0]));
            Ok((start.elapsed(), false))
        }
        Scenario::OrdinarySpace => {
            let start = Instant::now();
            let frame = engine.handle(KeyEvent::Space);
            let elapsed = start.elapsed();
            if frame.commit != ordinary {
                return Err("ordinary Space changed the prepared word".into());
            }
            Ok((elapsed, false))
        }
        Scenario::NewWord => {
            let first = prepare_join(engine, a, b)?;
            finish_join(engine, first, &expected)?;
            let next = Part::joined(c, d);
            let index = prepare_join(engine, c, d)?;
            let elapsed = finish_join(engine, index, &next)?;
            let found = visible(engine, c, d, true);
            if !found {
                return Err(format!("new word `{next}` absent on next input").into());
            }
            Ok((elapsed, found))
        }
        Scenario::FirstOverflow => {
            let index = prepare_join(engine, a, b)?;
            let elapsed = finish_join(engine, index, &expected)?;
            let found = visible(engine, a, b, true);
            if !found {
                return Err(format!("new word `{expected}` absent on next input").into());
            }
            Ok((elapsed, found))
        }
        Scenario::HiddenRevive => {
            if !visible(engine, a, b, false) || visible(engine, a, b, true) {
                return Err(
                    "legacy fixture must start visible without a confirmed expression".into(),
                );
            }
            let index = prepare_join(engine, c, d)?;
            finish_join(engine, index, &Part::joined(c, d))?;
            for _ in 0..6 {
                engine.reset();
                type_keys(engine, &a.keys);
                engine.handle(KeyEvent::Space);
            }
            engine.persist()?;
            if visible(engine, a, b, false) || visible(engine, a, b, true) {
                return Err("legacy word remained visible before reconfirmation".into());
            }
            if !visible(engine, c, d, true) {
                return Err("confirmed expression incorrectly followed legacy heat hiding".into());
            }
            let index = prepare_join(engine, a, b)?;
            let elapsed = finish_join(engine, index, &expected)?;
            let found = visible(engine, a, b, true);
            if !found || !visible(engine, c, d, true) {
                return Err(
                    "manual rejoin failed to confirm the hidden word or lost retention".into(),
                );
            }
            Ok((elapsed, found))
        }
        Scenario::Maintain => {
            let index = prepare_join(engine, a, b)?;
            finish_join(engine, index, &expected)?;
            let start = Instant::now();
            let outcome = engine.maintain()?;
            let elapsed = start.elapsed();
            if outcome != MaintainOutcome::Merged {
                return Err(format!("maintain returned {outcome:?}").into());
            }
            Ok((elapsed, visible(engine, a, b, true)))
        }
    }
}

fn nearest_rank(samples: &[Duration], percent: usize) -> Duration {
    let mut ordered = samples.to_vec();
    ordered.sort_unstable();
    let rank = (percent * ordered.len()).div_ceil(100).max(1) - 1;
    ordered[rank]
}

fn stats(samples: &[Duration]) -> (u128, u128, u128) {
    (
        nearest_rank(samples, 50).as_micros(),
        nearest_rank(samples, 99).as_micros(),
        samples.iter().max().map_or(0, Duration::as_micros),
    )
}

fn check_caps(sizes: TableSizes, config: LearnerConfig) -> Result<(), Box<dyn std::error::Error>> {
    if sizes.user_words > config.max_user_words
        || sizes.counts > config.max_counts
        || sizes.ngrams > config.max_transitions
    {
        return Err(format!("capacity exceeded: {sizes:?}").into());
    }
    Ok(())
}

fn churn_word(symbols: &[Part], ordinal: usize, width: usize) -> Vec<Part> {
    let space = RADIX.pow(width as u32);
    let mut value = ordinal % space;
    let mut out = Vec::with_capacity(width);
    for _ in 0..width {
        out.push(symbols[value % RADIX].clone());
        value /= RADIX;
    }
    out
}

struct ChurnCommit {
    text: String,
    keys: Vec<u8>,
}

fn churn(
    engine: &mut Engine,
    base: &Base,
    baseline: &FileLearner,
    symbols: &[Part],
    number: usize,
) -> Result<Option<ChurnCommit>, Box<dyn std::error::Error>> {
    let width = if number < RADIX.pow(4) { 4 } else { 5 };
    let parts = churn_word(symbols, number, width);
    let expected = parts.iter().map(|p| p.text.as_str()).collect::<String>();
    let keys = parts
        .iter()
        .flat_map(|p| p.keys.iter().copied())
        .collect::<Vec<_>>();
    // 先排除已经存在的整词，长跑的每次上屏才确实建出不同的新文本。
    let syllables = parts.iter().map(|part| part.syllable).collect::<Vec<_>>();
    let existing = base.dict.find(&syllables, &expected).is_some()
        || baseline
            .user_words()
            .is_some_and(|book| book.find(&syllables, &expected).is_some());
    if existing {
        return Ok(None);
    }
    engine.reset();
    type_keys(engine, &keys);
    if selection(engine, &expected).is_ok() {
        return Ok(None);
    }
    for part in &parts[..parts.len() - 1] {
        let index = selection(engine, &part.text)?;
        if engine
            .handle_with_selection_intent(
                KeyEvent::Select(index),
                engine::SelectionIntent::Explicit,
            )
            .commit
            .is_some()
        {
            return Err("churn committed early".into());
        }
    }
    let last = parts.last().ok_or("churn word has no parts")?;
    let index = selection(engine, &last.text)?;
    let frame = engine
        .handle_with_selection_intent(KeyEvent::Select(index), engine::SelectionIntent::Explicit);
    if frame.commit.as_deref() != Some(&expected) {
        return Err(format!("churn committed {:?}, expected {expected}", frame.commit).into());
    }
    Ok(Some(ChurnCommit {
        text: expected,
        keys,
    }))
}

fn churn_visible(engine: &mut Engine, expected: &str, keys: &[u8]) -> bool {
    engine.reset();
    type_keys(engine, keys);
    let found = engine.candidates(0, usize::MAX).iter().any(|candidate| {
        matches!(
            candidate.kind,
            engine::CandidateKind::PersonalExpression { .. }
        ) && engine.resolve(&candidate.text) == expected
    });
    engine.handle(KeyEvent::Escape);
    found
}

pub fn run(options: &Options) -> CommandResult {
    if options.trials == 0 || options.rounds == 0 {
        return Err("trials and rounds must be positive".into());
    }
    let scheme = InputScheme::by_name(&options.scheme).ok_or("unknown scheme")?;
    let base = Base::open(&options.dict)?;
    let symbols = parts(&base, &scheme)?;
    let baseline_copy = copy_tables(&options.learner)?;
    let baseline = FileLearner::open(baseline_copy.path(), LearnerConfig::default());
    if baseline.load_report() != &learning::LoadReport::default() {
        return Err(format!(
            "learning input did not load cleanly: {:?}",
            baseline.load_report()
        )
        .into());
    }
    let mut probe = trial(options, &scheme, LearnerConfig::default(), None)?;
    let (a, b) = target(&mut probe.engine, &base, &baseline, &symbols, None)?;
    let (c, d) = target(
        &mut probe.engine,
        &base,
        &baseline,
        &symbols,
        Some(&Part::joined(&a, &b)),
    )?;
    drop(probe);
    let mut report = String::new();
    writeln!(
        report,
        "bench-learning scheme={} seed={} trials={} rounds={} churn_commits={} overflow_target={} steady_target={}",
        options.scheme,
        options.seed,
        options.trials,
        options.rounds,
        options.churn_commits,
        Part::joined(&a, &b),
        Part::joined(&c, &d)
    )?;
    let config = LearnerConfig::default();
    let baseline_sizes = baseline.table_sizes();
    writeln!(
        report,
        "start_words={} start_counts={} start_ngrams={} full_capacity={}",
        baseline_sizes.user_words,
        baseline_sizes.counts,
        baseline_sizes.ngrams,
        baseline_sizes.user_words == config.max_user_words
            && baseline_sizes.counts == config.max_counts
            && baseline_sizes.ngrams == config.max_transitions
    )?;

    for scenario in Scenario::ALL {
        for round in 1..=options.rounds {
            let mut samples = Vec::with_capacity(options.trials);
            for trial_number in 1..=options.trials {
                let scenario_config = if matches!(scenario, Scenario::HiddenRevive) {
                    LearnerConfig {
                        heat_half_life: 1.0,
                        ..config
                    }
                } else {
                    config
                };
                let mut state = trial(
                    options,
                    &scheme,
                    scenario_config,
                    match scenario {
                        Scenario::HiddenRevive => Some((&a, &b)),
                        Scenario::Maintain => Some((&c, &d)),
                        _ => None,
                    },
                )?;
                if state.start != baseline_sizes {
                    return Err("trial start differs from baseline".into());
                }
                let (duration, visible) = measure(scenario, &mut state, &a, &b, &c, &d)?;
                state.refresh_sizes();
                let sizes = state.sizes.get();
                check_caps(sizes, config)?;
                let preparation = if let Some(prepared) = state.ordinary_prepared {
                    if prepared != sizes {
                        return Err("ordinary Space changed prepared table sizes".into());
                    }
                    format!(
                        " prepared_words={} prepared_counts={} prepared_ngrams={}",
                        prepared.user_words, prepared.counts, prepared.ngrams
                    )
                } else {
                    String::new()
                };
                writeln!(
                    report,
                    "scenario={} round={} trial={} elapsed_us={} start_words={} start_counts={} start_ngrams={} words={} counts={} ngrams={} new_word_visible={}{}{}",
                    scenario.name(),
                    round,
                    trial_number,
                    duration.as_micros(),
                    state.start.user_words,
                    state.start.counts,
                    state.start.ngrams,
                    sizes.user_words,
                    sizes.counts,
                    sizes.ngrams,
                    visible,
                    preparation,
                    if matches!(scenario, Scenario::HiddenRevive) {
                        " legacy_hidden=true confirmed_retained=true"
                    } else {
                        ""
                    }
                )?;
                samples.push(duration);
            }
            let (p50, p99, max) = stats(&samples);
            writeln!(
                report,
                "scenario={} round={} samples={} p50_us={} p99_us={} max_us={}",
                scenario.name(),
                round,
                samples.len(),
                p50,
                p99,
                max
            )?;
        }
    }

    if options.churn_commits > 0 {
        if options.churn_commits > RADIX.pow(5) {
            return Err("churn-commits exceeds the distinct-word range".into());
        }
        let mut state = trial(options, &scheme, config, None)?;
        let shift = (options.seed as usize) % RADIX.pow(4);
        let mut completed = 0;
        for ordinal in 0..RADIX.pow(5) {
            if completed == options.churn_commits {
                break;
            }
            let number = if ordinal < RADIX.pow(4) {
                (ordinal + shift) % RADIX.pow(4)
            } else {
                ordinal
            };
            let Some(commit) = churn(&mut state.engine, &base, &baseline, &symbols, number)? else {
                continue;
            };
            completed += 1;
            if completed % CHECK_EVERY == 0 || completed == options.churn_commits {
                state.refresh_sizes();
                let sizes = state.sizes.get();
                check_caps(sizes, config)?;
                if !churn_visible(&mut state.engine, &commit.text, &commit.keys) {
                    return Err(format!(
                        "latest churn word `{}` invisible at {completed}",
                        commit.text
                    )
                    .into());
                }
                writeln!(
                    report,
                    "churn_commits={} words={} counts={} ngrams={} latest_visible=true",
                    completed, sizes.user_words, sizes.counts, sizes.ngrams
                )?;
            }
        }
        if completed != options.churn_commits {
            return Err(format!("only {completed} fresh words available for churn").into());
        }
    }
    print!("{report}");
    if let Some(path) = &options.report {
        if let Some(parent) = path.parent().filter(|p| !p.as_os_str().is_empty()) {
            std::fs::create_dir_all(parent)?;
        }
        std::fs::write(path, report)?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_nine_key_benchmark_scheme_explicitly() {
        let tmp = tempfile::tempdir().unwrap();
        let dict = engine::testkit::write_sample_lx(tmp.path());
        let base = Base::open(&dict).unwrap();
        let error = match parts(&base, &InputScheme::NineKey) {
            Ok(_) => panic!("bench-learning must reject the nine-key scheme"),
            Err(error) => error.to_string(),
        };
        assert_eq!(error, "bench-learning does not support ninekey");
    }

    #[test]
    fn measured_learner_recalls_confirmed_expression_beyond_legacy_word_limit() {
        let tmp = tempfile::tempdir().unwrap();
        let dict = engine::testkit::write_sample_lx(tmp.path());
        let text = "浩".repeat(9);
        std::fs::write(
            tmp.path().join("expressions-v1.tsv"),
            format!("# learning v1 tick=1\nhao hao hao hao hao hao hao hao hao\t{text}\t1\t1\n"),
        )
        .unwrap();
        let learner = FileLearner::open(tmp.path(), LearnerConfig::default());
        let mut engine = Engine::new(
            Base::open(&dict).unwrap(),
            EngineConfig::new(InputScheme::QuanPin),
        )
        .with_learner(Box::new(MeasuredLearner {
            sizes: Rc::new(Cell::new(learner.table_sizes())),
            capture_sizes: Rc::new(Cell::new(false)),
            inner: learner,
        }));
        type_keys(&mut engine, "hao".repeat(9).as_bytes());
        let index =
            selection(&engine, &text).expect("benchmark adapter must retain exact-query recall");
        assert!(matches!(
            engine.candidates(index as usize, 1)[0].kind,
            engine::CandidateKind::PersonalExpression { .. }
        ));
        assert_eq!(
            engine.handle(KeyEvent::Select(index)).commit.as_deref(),
            Some(text.as_str())
        );
    }

    #[test]
    fn copied_inputs_preserve_optional_expression_source() {
        let tmp = tempfile::tempdir().unwrap();
        for name in TABLE_FILES {
            std::fs::write(tmp.path().join(name), "# learning v1 tick=1\n").unwrap();
        }
        let absent = copy_tables(tmp.path()).unwrap();
        assert!(!absent.path().join("expressions-v1.tsv").exists());
        let source = "# learning v1 tick=1\nhao hao\t好好\t1\t1\n";
        std::fs::write(tmp.path().join("expressions-v1.tsv"), source).unwrap();
        let copy = copy_tables(tmp.path()).unwrap();
        assert_eq!(
            std::fs::read_to_string(copy.path().join("expressions-v1.tsv")).unwrap(),
            source
        );
    }

    #[test]
    fn nearest_rank_uses_the_last_of_thirty_samples_for_p99() {
        let samples = (1..=30).map(Duration::from_micros).collect::<Vec<_>>();
        assert_eq!(stats(&samples), (15, 30, 30));
    }
}
