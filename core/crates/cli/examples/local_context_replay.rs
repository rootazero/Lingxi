//! Offline stdin/stdout harness. No kind6 delivery or production profile override.
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

use ai::LocalContextScore;
use engine::{Base, CandidateKind, Engine, EngineConfig, InputScheme, KeyEvent};
use serde::{Deserialize, Serialize};
use std::io::{self, BufRead, Write};

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
enum Case {
    Gate {
        id: String,
        context: String,
        candidates: Vec<String>,
        with_context: Vec<f32>,
        without_context: Vec<f32>,
    },
    Pool {
        id: String,
        setup_keys: String,
        target_keys: String,
        scheme: Option<String>,
    },
    /// A production shaped context record: the harness rebuilds the frozen model window with
    /// the same window rule the local model path uses.
    Input {
        id: String,
        segments: Vec<Segment>,
        selected_prefix: String,
    },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Segment {
    segment_id: u64,
    text: String,
}

#[derive(Serialize)]
struct Decision {
    id: String,
    winner: Option<usize>,
    best: usize,
    margin: Option<f64>,
    gain: f64,
}

#[derive(Serialize)]
struct ModelInput {
    id: String,
    context: Option<String>,
}

/// Rebuilds the frozen model window from an owned context record and the selected prefix.
fn model_input(
    id: String,
    segments: Vec<Segment>,
    selected_prefix: String,
) -> Result<ModelInput, &'static str> {
    let record = ai::ContextRecord {
        segments: segments
            .into_iter()
            .map(|segment| ai::TrackBCContextSegment {
                segment_id: segment.segment_id,
                text: segment.text,
            })
            .collect(),
    };
    record.validate().map_err(|_| "invalid context record")?;
    let window = record.request_window(
        ai::L2_REQUEST_CONTEXT_SEGMENTS,
        ai::L2_REQUEST_CONTEXT_BYTES,
    );
    Ok(ModelInput {
        id,
        context: ai::local_context_model_input(&window, &selected_prefix),
    })
}

fn evaluate(
    id: String,
    context: &str,
    texts: &[String],
    with: &[f32],
    without: &[f32],
) -> Result<Decision, &'static str> {
    if texts.is_empty()
        || texts.len() != with.len()
        || texts.len() != without.len()
        || with.iter().chain(without).any(|v| !v.is_finite())
    {
        return Err("invalid score alignment or values");
    }
    let scores: Vec<_> = texts
        .iter()
        .zip(with)
        .zip(without)
        .map(|((text, with), without)| LocalContextScore {
            text,
            with_context: *with,
            without_context: *without,
        })
        .collect();
    let length = texts[0].chars().count();
    let mut best = 0;
    for index in 1..texts.len() {
        if texts[index].chars().count() == length && with[index] > with[best] {
            best = index;
        }
    }
    let rival = with
        .iter()
        .enumerate()
        .filter(|(i, _)| *i != best && texts[*i].chars().count() == length)
        .map(|(_, value)| f64::from(*value))
        .max_by(f64::total_cmp);
    Ok(Decision {
        id,
        winner: ai::local_context_winner(context, &scores),
        best,
        margin: rival.map(|value| f64::from(with[best]) - value),
        gain: (f64::from(with[best]) - f64::from(with[0]))
            - (f64::from(without[best]) - f64::from(without[0])),
    })
}

fn eligible_preview(engine: &Engine) -> Vec<usize> {
    let frame = engine.frame();
    let Some(first) = frame.candidates.first() else {
        return vec![];
    };
    let length = engine.resolve(&first.text).chars().count();
    if !(ai::LOCAL_CONTEXT_MIN_TEXT_SCALARS..=ai::LOCAL_CONTEXT_MAX_TEXT_SCALARS).contains(&length)
    {
        return vec![];
    }
    let Some(pinyin) = engine.l2_request_pinyin() else {
        return vec![];
    };
    let syllables: Vec<_> = pinyin.split_whitespace().map(str::to_owned).collect();
    let stamp = engine.l2_registration_stamp();
    let indices: Vec<_> = frame
        .candidates
        .iter()
        .enumerate()
        .filter_map(|(index, candidate)| {
            if u64::from(candidate.key_span)
                != stamp.remaining_key_span.end - stamp.remaining_key_span.start
                || matches!(
                    candidate.kind,
                    CandidateKind::Raw | CandidateKind::Completion
                )
            {
                return None;
            }
            let mut claim = format::ai_contract::L2CandidateClaim {
                text: engine.resolve(&candidate.text).to_owned(),
                normalized_syllables: syllables.clone(),
                typed_syllables: syllables.clone(),
                continuation_syllables: vec![],
                key_span: stamp.remaining_key_span,
                proof_digest: [0; 32],
                proof_kind: format::ai_contract::ProofKind::Exact,
                source: format::ai_contract::CandidateSource::L2Candidate,
            };
            claim.proof_digest = claim.digest_for(&stamp);
            engine
                .prove_l2_candidate_strict(&claim, &stamp)
                .ok()
                .map(|_| index)
        })
        .take(ai::LOCAL_CONTEXT_PREVIEW_ITEMS)
        .filter(|index| {
            engine
                .resolve(&frame.candidates[*index].text)
                .chars()
                .count()
                == length
        })
        .collect();
    if indices.first() != Some(&0) || indices.len() < 2 {
        return vec![];
    }
    indices
}

#[derive(Serialize)]
struct Pool {
    id: String,
    committed: String,
    candidates: Vec<String>,
    eligible_indices: Vec<usize>,
}

fn pool(engine: &mut Engine, id: String, setup: &str, target: &str) -> Pool {
    engine.reset();
    for key in setup.bytes() {
        engine.handle(KeyEvent::Char(key));
    }
    let committed = engine.handle(KeyEvent::Space).commit.unwrap_or_default();
    for key in target.bytes() {
        engine.handle(KeyEvent::Char(key));
    }
    Pool {
        id,
        committed,
        candidates: engine
            .frame()
            .candidates
            .iter()
            .map(|c| engine.resolve(&c.text).to_owned())
            .collect(),
        eligible_indices: eligible_preview(engine),
    }
}

fn replay(
    input: impl BufRead,
    mut output: impl Write,
    mut engine: Option<Engine>,
) -> Result<(), Box<dyn std::error::Error>> {
    for line in input.lines() {
        let input: Case = serde_json::from_str(&line?).map_err(|_| "invalid replay record")?;
        match input {
            Case::Gate {
                id,
                context,
                candidates,
                with_context,
                without_context,
            } => {
                serde_json::to_writer(
                    &mut output,
                    &evaluate(id, &context, &candidates, &with_context, &without_context)?,
                )?;
            }
            Case::Pool {
                id,
                setup_keys,
                target_keys,
                scheme,
            } => {
                if !setup_keys
                    .bytes()
                    .chain(target_keys.bytes())
                    .all(|b| b.is_ascii_lowercase() || b == b'\'')
                {
                    return Err("invalid replay keys".into());
                }
                let name = scheme.as_deref().unwrap_or("quanpin");
                let scheme = InputScheme::by_name(name).ok_or("unknown replay input scheme")?;
                let engine = engine.as_mut().ok_or("dictionary required")?;
                engine.set_scheme(scheme);
                serde_json::to_writer(&mut output, &pool(engine, id, &setup_keys, &target_keys))?;
            }
            Case::Input {
                id,
                segments,
                selected_prefix,
            } => {
                serde_json::to_writer(&mut output, &model_input(id, segments, selected_prefix)?)?;
            }
        }
        writeln!(output)?;
    }
    output.flush()?;
    Ok(())
}

fn run() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = std::env::args().skip(1).collect();
    if let [command, domain, tsv, output] = args.as_slice()
        && command == "--build-controlled-domain"
    {
        use std::{fs, path::Path};

        let domain = engine::Dictionary::open(Path::new(domain))?;
        let additions = engine::Dictionary::parse_tsv(&fs::read_to_string(tsv)?)?;
        engine::Dictionary::merge([domain, additions])?.save(Path::new(output), 1)?;
        return Ok(());
    }
    let base = args
        .first()
        .map(|p| Base::open(std::path::Path::new(p)))
        .transpose()?;
    let base = if let Some(path) = args.get(1) {
        base.map(|b| engine::Dictionary::open(std::path::Path::new(path)).map(|d| b.with_domain(d)))
            .transpose()?
    } else {
        base
    };
    replay(
        io::stdin().lock(),
        io::BufWriter::new(io::stdout().lock()),
        base.map(|b| Engine::new(b, EngineConfig::default())),
    )
}

fn main() {
    if let Err(error) = run() {
        eprintln!("offline replay failed: {error}");
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The frozen L2 typing history corpus lives next to this example.
    fn corpus_records(file: &str) -> Vec<serde_json::Value> {
        let path = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../tools/experiments/typing_context")
            .join(file);
        let text = std::fs::read_to_string(&path)
            .unwrap_or_else(|error| panic!("read corpus {file}: {error}"));
        text.lines()
            .filter(|line| !line.trim().is_empty())
            .map(|line| serde_json::from_str(line).expect("corpus record must be json"))
            .collect()
    }

    fn corpus_segments(record: &serde_json::Value) -> Vec<Segment> {
        record["segments"]
            .as_array()
            .expect("corpus record must carry segments")
            .iter()
            .map(|segment| Segment {
                segment_id: segment["segment_id"].as_u64().expect("segment id"),
                text: segment["text"].as_str().expect("segment text").to_owned(),
            })
            .collect()
    }

    fn corpus_frame(record: &serde_json::Value, key: &str) -> Vec<String> {
        record[key]
            .as_array()
            .expect("corpus frame")
            .iter()
            .map(|value| value.as_str().expect("candidate").to_owned())
            .collect()
    }

    #[test]
    fn pool_replays_xiaohe_then_defaults_to_quanpin() {
        let input = concat!(
            r#"{"kind":"pool","id":"xiaohe","setup_keys":"","target_keys":"nihc","scheme":"xiaohe"}"#,
            "\n",
            r#"{"kind":"pool","id":"quanpin","setup_keys":"","target_keys":"nihao"}"#,
            "\n"
        );
        let base = Base::from_tsv("你好\tni hao\t100\n你号\tni hao\t80\n").unwrap();
        let mut output = vec![];
        replay(
            input.as_bytes(),
            &mut output,
            Some(Engine::new(base, EngineConfig::default())),
        )
        .unwrap();
        let rows: Vec<serde_json::Value> = String::from_utf8(output)
            .unwrap()
            .lines()
            .map(|line| serde_json::from_str(line).unwrap())
            .collect();
        for row in rows {
            assert_eq!(row["candidates"][0], "你好");
            assert_eq!(row["eligible_indices"], serde_json::json!([0, 1]));
        }
    }

    #[test]
    fn jsonl_stream_uses_real_gate_and_engine() {
        let input = concat!(
            r#"{"kind":"gate","id":"toy","context":"前文","candidates":["甲","乙"],"with_context":[-5,-1],"without_context":[-2,-2]}"#,
            "\n",
            r#"{"kind":"pool","id":"toy","setup_keys":"jia","target_keys":"jia"}"#,
            "\n"
        );
        let base = Base::from_tsv("甲\tjia\t100\n假\tjia\t80\n").unwrap();
        let mut output = vec![];
        replay(
            input.as_bytes(),
            &mut output,
            Some(Engine::new(base, EngineConfig::default())),
        )
        .unwrap();
        let rows: Vec<serde_json::Value> = String::from_utf8(output)
            .unwrap()
            .lines()
            .map(|line| serde_json::from_str(line).unwrap())
            .collect();
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0]["winner"], 1);
        assert_eq!(rows[1]["committed"], "甲");
    }

    #[test]
    fn input_records_rebuild_the_frozen_model_window() {
        let input = concat!(
            r#"{"kind":"input","id":"toy","segments":[{"segment_id":1,"text":"已确认，好。"}],"selected_prefix":""}"#,
            "\n",
            r#"{"kind":"input","id":"empty","segments":[],"selected_prefix":""}"#,
            "\n",
            r#"{"kind":"input","id":"prefix","segments":[{"segment_id":1,"text":"甲"}],"selected_prefix":"乙"}"#,
            "\n"
        );
        let mut output = vec![];
        replay(input.as_bytes(), &mut output, None).unwrap();
        let rows: Vec<serde_json::Value> = String::from_utf8(output)
            .unwrap()
            .lines()
            .map(|line| serde_json::from_str(line).unwrap())
            .collect();
        assert_eq!(rows.len(), 3);
        assert_eq!(rows[0]["id"], "toy");
        assert_eq!(rows[0]["context"], "已确认，好。");
        assert!(rows[1]["context"].is_null());
        assert_eq!(rows[2]["context"], "甲乙");
    }

    #[test]
    fn input_records_keep_the_last_sixty_four_scalars_and_the_window_budget() {
        let long = "甲".repeat(70);
        let input = format!(
            "{{\"kind\":\"input\",\"id\":\"toy\",\"segments\":[{{\"segment_id\":1,\"text\":\"{long}\"}}],\"selected_prefix\":\"\"}}\n"
        );
        let mut output = vec![];
        replay(input.as_bytes(), &mut output, None).unwrap();
        let rows: Vec<serde_json::Value> = String::from_utf8(output)
            .unwrap()
            .lines()
            .map(|line| serde_json::from_str(line).unwrap())
            .collect();
        assert_eq!(rows[0]["context"].as_str().unwrap().chars().count(), 64);
    }

    #[test]
    fn input_records_reject_invalid_context_records() {
        for input in [
            r#"{"kind":"input","id":"toy","segments":[{"segment_id":1,"text":"甲"},{"segment_id":1,"text":"乙"}],"selected_prefix":""}"#,
            r#"{"kind":"input","id":"toy","segments":[{"segment_id":1,"text":"甲","extra":1}],"selected_prefix":""}"#,
        ] {
            assert!(replay(input.as_bytes(), vec![], None).is_err());
        }
    }

    #[test]
    fn jsonl_stream_propagates_buffered_output_failure() {
        struct BrokenPipeWriter;
        impl Write for BrokenPipeWriter {
            fn write(&mut self, _: &[u8]) -> io::Result<usize> {
                Err(io::ErrorKind::BrokenPipe.into())
            }

            fn flush(&mut self) -> io::Result<()> {
                Ok(())
            }
        }
        let input = r#"{"kind":"gate","id":"toy","context":"前文","candidates":["甲","乙"],"with_context":[-5,-1],"without_context":[-2,-2]}"#;
        let error = replay(input.as_bytes(), io::BufWriter::new(BrokenPipeWriter), None)
            .expect_err("final buffered output failure must propagate");
        assert_eq!(
            error.downcast_ref::<io::Error>().unwrap().kind(),
            io::ErrorKind::BrokenPipe
        );
    }

    #[test]
    fn parser_rejects_bad_records_and_keys_without_echoing_text() {
        for input in [
            "private-raw-text",
            r#"{"kind":"unknown"}"#,
            r#"{"kind":"pool","id":"toy","setup_keys":"","target_keys":"JIA"}"#,
            r#"{"kind":"pool","id":"toy","setup_keys":"","target_keys":"jia"}"#,
            r#"{"kind":"gate","id":"toy","context":"前文","candidates":["甲"],"with_context":[],"without_context":[]}"#,
        ] {
            let result = replay(input.as_bytes(), vec![], None);
            assert!(result.is_err());
            assert!(!result.unwrap_err().to_string().contains("private-raw-text"));
        }
    }

    #[test]
    fn actual_gate_and_all_rival_diagnostics() {
        let texts = ["甲", "乙", "丙"].map(str::to_owned);
        let decision = evaluate(
            "toy".into(),
            "前文",
            &texts,
            &[-5.0, -1.0, -4.0],
            &[-2.0; 3],
        )
        .unwrap();
        assert_eq!(decision.winner, Some(1));
        assert_eq!(decision.best, 1);
        assert_eq!(decision.margin, Some(3.0));
        assert_eq!(decision.gain, 4.0);
        assert_eq!(
            evaluate("toy".into(), "", &texts, &[-5.0, -1.0, -4.0], &[-2.0; 3])
                .unwrap()
                .winner,
            None
        );
    }

    #[test]
    fn rejects_misaligned_non_finite_and_empty_scores() {
        let texts = vec!["甲".into(), "乙".into()];
        assert!(evaluate("toy".into(), "前文", &texts, &[-1.0], &[-2.0; 2]).is_err());
        assert!(evaluate("toy".into(), "前文", &texts, &[f32::NAN; 2], &[-2.0; 2]).is_err());
        assert!(evaluate("toy".into(), "前文", &[], &[], &[]).is_err());
    }

    #[test]
    fn corpus_windows_match_the_production_rule() {
        for file in ["dev.jsonl", "heldout.jsonl"] {
            for record in corpus_records(file) {
                let id = record["id"].as_str().expect("corpus id").to_owned();
                let prefix = record["selected_prefix"]
                    .as_str()
                    .expect("selected prefix")
                    .to_owned();
                let segments = corpus_segments(&record);
                let context = ai::ContextRecord {
                    segments: segments
                        .iter()
                        .map(|segment| ai::TrackBCContextSegment {
                            segment_id: segment.segment_id,
                            text: segment.text.clone(),
                        })
                        .collect(),
                };
                let window = context.request_window(
                    ai::L2_REQUEST_CONTEXT_SEGMENTS,
                    ai::L2_REQUEST_CONTEXT_BYTES,
                );
                let frozen: Vec<(u64, String)> = record["bounded_segments"]
                    .as_array()
                    .expect("bounded segments")
                    .iter()
                    .map(|segment| {
                        (
                            segment["segment_id"].as_u64().expect("segment id"),
                            segment["text"].as_str().expect("segment text").to_owned(),
                        )
                    })
                    .collect();
                let produced: Vec<(u64, String)> = window
                    .segments
                    .iter()
                    .map(|segment| (segment.segment_id, segment.text.clone()))
                    .collect();
                assert_eq!(
                    produced, frozen,
                    "frozen bounded segments mismatch for {}",
                    record["id"]
                );
                let built = model_input(id, segments, prefix).expect("corpus record must build");
                assert_eq!(
                    built.context.as_deref(),
                    record["expected_context"].as_str(),
                    "frozen window mismatch for {}",
                    record["id"]
                );
            }
        }
    }

    #[test]
    fn corpus_splits_never_share_a_cluster() {
        let clusters = |file: &str| -> std::collections::BTreeSet<String> {
            corpus_records(file)
                .iter()
                .filter_map(|record| record["cluster"].as_str().map(str::to_owned))
                .collect()
        };
        let dev = clusters("dev.jsonl");
        let heldout = clusters("heldout.jsonl");
        assert!(!dev.is_empty() && !heldout.is_empty());
        assert!(dev.is_disjoint(&heldout), "dev and heldout share a cluster");
        for cluster in &dev {
            assert!(
                cluster.starts_with("dev-"),
                "cluster {cluster} in the wrong split"
            );
        }
        for cluster in &heldout {
            assert!(
                cluster.starts_with("heldout-"),
                "cluster {cluster} in the wrong split"
            );
        }
    }

    #[test]
    fn corpus_labels_match_the_frozen_dictionary_frames() {
        for file in ["dev.jsonl", "heldout.jsonl"] {
            for record in corpus_records(file) {
                if record["kind"] != "case" {
                    continue;
                }
                let id = record["id"].as_str().expect("corpus id");
                let target = record["target"].as_str().expect("target");
                let official = corpus_frame(&record, "l1_frame_candidates");
                let controlled = corpus_frame(&record, "controlled_l1_frame_candidates");
                match record["category"].as_str().expect("category") {
                    "candidate_absent" => {
                        assert!(!official.contains(&target.to_owned()), "{id}");
                        assert_eq!(record["target_in_dictionary"], false, "{id}");
                        assert_eq!(record["controlled_target_in_dictionary"], true, "{id}");
                        assert!(controlled.contains(&target.to_owned()), "{id}");
                    }
                    "strict_preview_absent" => {
                        assert_eq!(record["target_in_dictionary"], true, "{id}");
                        assert!(!official.contains(&target.to_owned()), "{id}");
                        assert!(!controlled.contains(&target.to_owned()), "{id}");
                    }
                    "semantic" => {
                        assert_eq!(record["target_in_dictionary"], true, "{id}");
                        let rank = official.iter().position(|candidate| candidate == target);
                        if record["case"] == "semantic_rescue" {
                            assert!(rank.is_some_and(|index| index > 0), "{id}");
                            let strict = corpus_frame(&record, "strict_preview_candidates");
                            assert!(
                                strict.iter().skip(1).any(|candidate| candidate == target),
                                "{id}"
                            );
                        } else {
                            assert_eq!(rank, Some(0), "{id}");
                        }
                    }
                    "model_unknown_character" => {
                        assert_eq!(record["target_in_dictionary"], true, "{id}");
                    }
                    other => panic!("unknown category {other} in {id}"),
                }
            }
        }
    }

    #[test]
    fn corpus_context_never_leaks_the_target() {
        for file in ["dev.jsonl", "heldout.jsonl"] {
            for record in corpus_records(file) {
                if record["kind"] != "case" {
                    continue;
                }
                let target = record["target"].as_str().expect("target");
                let mut text = String::new();
                for key in ["segments", "long_term_segments"] {
                    for segment in record[key].as_array().expect("segments") {
                        text.push_str(segment["text"].as_str().expect("segment text"));
                    }
                }
                if let Some(context) = record["expected_context"].as_str() {
                    text.push_str(context);
                }
                assert!(
                    !text.contains(target),
                    "{} leaks the target into the model input",
                    record["id"]
                );
            }
        }
    }

    #[test]
    fn real_engine_strict_reading_and_full_span_window() {
        let base = Base::from_tsv("甲\tjia\t100\n假\tjia\t80\n乙\tyi\t90\n").unwrap();
        let mut engine = Engine::new(base, EngineConfig::default());
        let result = pool(&mut engine, "toy".into(), "", "jia");
        assert_eq!(result.eligible_indices, vec![0, 1]);
        assert_eq!(result.candidates[0], "甲");
        assert_eq!(
            pool(&mut engine, "toy".into(), "", "j").eligible_indices,
            Vec::<usize>::new()
        );
    }
}
