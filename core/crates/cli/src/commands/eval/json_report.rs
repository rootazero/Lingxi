//! 版本1结构化报告；所有率取0..1，分子分母保留整数，零样本为null。
use super::{Options, Pass, Setup, learn::TeachingRecord, metrics, set::Case};
use serde::Serialize;
use serde_json::{Value, json};
use std::collections::BTreeMap;
use std::path::Path;

#[derive(Serialize)]
pub(super) struct CaseResult {
    pub data_row: usize,
    pub physical_line: usize,
    pub status: &'static str,
    pub reason: Option<&'static str>,
    pub reference: String,
    pub hypothesis: Option<String>,
    pub typed_keys: String,
    pub canonical_keys: Option<Value>,
    pub matched: Option<usize>,
    pub ref_chars: usize,
    pub exact: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub diagnostics: Option<super::diagnostics::CandidateObservation>,
}

impl CaseResult {
    pub fn new(case: &Case, result: Result<String, &'static str>) -> Self {
        let reason = result.as_ref().err().copied();
        let hypothesis = result.ok();
        let matched = hypothesis
            .as_deref()
            .map(|h| metrics::char_matches(&case.sentence, h).0);
        let exact = hypothesis.as_deref().map(|h| h == case.sentence);
        Self {
            data_row: case.data_row,
            physical_line: case.line,
            status: if reason.is_some() {
                "skipped"
            } else {
                "evaluated"
            },
            reason,
            reference: case.sentence.clone(),
            hypothesis,
            typed_keys: case.keys.clone(),
            canonical_keys: case
                .canonical
                .as_ref()
                .map(|r| json!({"quanpin":r.quanpin,"xiaohe":r.xiaohe})),
            matched,
            ref_chars: case.sentence.chars().count(),
            exact,
            diagnostics: None,
        }
    }
}

#[derive(Serialize)]
struct CaseReport<'a> {
    #[serde(flatten)]
    result: &'a CaseResult,
    teaching: Option<&'a TeachingRecord>,
}

#[derive(Serialize)]
struct PassReport<'a> {
    kind: &'a str,
    totals: Value,
    #[serde(skip_serializing_if = "Option::is_none")]
    candidate_diagnostics: Option<Value>,
    cases: Vec<CaseReport<'a>>,
}

#[derive(Serialize)]
struct EvaluationReport<'a> {
    schema_version: u32,
    scheme: &'a str,
    set: &'a Path,
    set_sha256: &'a str,
    dict: &'a Path,
    domain: Option<&'a Path>,
    domain_bytes: Option<u64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    aux_table: Option<&'a Path>,
    engine_config: Value,
    learner_config: Value,
    learning_mode: &'a str,
    notes: &'a [String],
    teaching_summary: Option<Value>,
    passes: Vec<PassReport<'a>>,
}

fn ratio(n: usize, d: usize) -> Option<f64> {
    (d != 0).then_some(n as f64 / d as f64)
}

fn totals(pass: &Pass) -> Value {
    let s = &pass.stats;
    let buckets: Vec<Value> = metrics::BUCKETS.iter().zip(&s.buckets).map(|(&(name,_,_),b)| {
        json!({"name":name,"evaluated":b.sentences,"exact":b.exact,"matched":b.matched,"ref_chars":b.ref_chars,
            "char_accuracy":ratio(b.matched,b.ref_chars),"sentence_accuracy":ratio(b.exact,b.sentences)})
    }).collect();
    json!({"evaluated":s.evaluated,"skipped":s.skipped,"exact":s.exact,"matched":s.matched,"ref_chars":s.ref_chars,
        "keys":s.keys,"char_accuracy":ratio(s.matched,s.ref_chars),"sentence_accuracy":ratio(s.exact,s.evaluated),
        "typing_p50_us":s.p50_us(),"typing_p99_us":s.p99_us(),"commit_p50_us":s.commit_p50_us(),"commit_p99_us":s.commit_p99_us(),
        "buckets":buckets,"has_lm":pass.has_lm,"elapsed_seconds":pass.elapsed.as_secs_f64()})
}

fn engine_config(s: &Setup) -> Value {
    let c = &s.config;
    json!({"scheme":c.scheme.protocol_key(),"max_keys":c.max_keys,"max_candidates":c.max_candidates,
        "max_paths_per_start":c.max_paths_per_start,"max_word_syllables":c.max_word_syllables,
        "beam_width":c.beam_width,"span_candidates":c.span_candidates,"abbrev_span_candidates":c.abbrev_span_candidates,
        "backoff_penalty":c.backoff_penalty,"placeholder_score":c.placeholder_score,"user_unigram_floor":c.user_unigram_floor,
        "abbrev_penalty":c.abbrev_penalty,"partial_penalty":c.partial_penalty,"fuzzy_penalty":c.fuzzy_penalty,
        "correction_penalty":c.correction_penalty,"correction_enabled":c.correction_enabled,"whole_word_bonus":c.whole_word_bonus,
        "fuzzy_bits":c.fuzzy.bits(),"completion_min_syllables":c.completion_min_syllables,"completion_candidates":c.completion_candidates})
}

fn learner_config(s: &Setup) -> Value {
    let c = &s.learner_config;
    json!({"heat_half_life":c.heat_half_life,"user_word_hide_heat":c.user_word_hide_heat,"weight_cap":c.weight_cap,
        "explicit_selection_weight":c.explicit_selection_weight,"persist_every_commits":c.persist_every_commits,
        "max_counts":c.max_counts,"max_user_words":c.max_user_words,"max_transitions":c.max_transitions,"max_trigrams":c.max_trigrams,
        "personal_k":c.personal_k,"personal_mu_cap":c.personal_mu_cap,"personal_lambda":c.personal_lambda,"trigram_discount":c.trigram_discount})
}

pub(super) fn write(
    options: &Options,
    setup: &Setup,
    passes: &[(&str, &Pass)],
    taught: Option<&[TeachingRecord]>,
    notes: &[String],
) -> Result<(), Box<dyn std::error::Error>> {
    let Some(path) = &options.report_json else {
        return Ok(());
    };
    let records: BTreeMap<usize, &TeachingRecord> = taught
        .into_iter()
        .flatten()
        .map(|r| (r.data_row, r))
        .collect();
    let summary = taught.map(|records| {
        use super::teaching::TeachingCategory::*;
        let count = |category| records.iter().filter(|r| r.category == category).count();
        json!({"taught":records.len(),"aligned":count(Aligned),"raw":count(Raw),"unmatched":count(Unmatched),"ambiguous":count(Ambiguous)})
    });
    let report = EvaluationReport {
        schema_version: 1,
        scheme: &options.scheme,
        set: &options.set,
        set_sha256: &setup.set_sha256,
        dict: &options.dict,
        domain: options.domain.as_deref(),
        domain_bytes: setup.domain_bytes,
        aux_table: options.aux_table.as_deref(),
        engine_config: engine_config(setup),
        learner_config: learner_config(setup),
        learning_mode: if options.learn.is_some() {
            "teach-reopen"
        } else if options.learner.is_some() {
            options.learning.as_str()
        } else {
            "none"
        },
        notes,
        teaching_summary: summary,
        passes: passes
            .iter()
            .map(|(kind, pass)| PassReport {
                kind,
                totals: totals(pass),
                candidate_diagnostics: options
                    .candidate_diagnostics
                    .then(|| super::diagnostics::totals(pass)),
                cases: pass
                    .cases
                    .iter()
                    .map(|case| CaseReport {
                        result: case,
                        teaching: records.get(&case.data_row).copied(),
                    })
                    .collect(),
            })
            .collect(),
    };
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    std::fs::create_dir_all(parent)?;
    let mut temporary = tempfile::NamedTempFile::new_in(parent)?;
    serde_json::to_writer_pretty(temporary.as_file_mut(), &report)?;
    temporary.persist(path)?;
    Ok(())
}
