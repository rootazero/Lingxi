//! Offline stdin/stdout harness. No kind6 delivery or production profile override.
#![forbid(unsafe_code)]
#![cfg_attr(test, allow(clippy::unwrap_used, clippy::expect_used))]

use ai::LocalContextScore;
use engine::{Base, CandidateKind, Engine, EngineConfig, KeyEvent};
use serde::{Deserialize, Serialize};
use std::io::{self, BufRead, Write};

#[derive(Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
enum Input {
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
    },
}

#[derive(Serialize)]
struct Decision {
    id: String,
    winner: Option<usize>,
    best: usize,
    margin: Option<f64>,
    gain: f64,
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
        let input: Input = serde_json::from_str(&line?).map_err(|_| "invalid replay record")?;
        match input {
            Input::Gate {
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
            Input::Pool {
                id,
                setup_keys,
                target_keys,
            } => {
                if !setup_keys
                    .bytes()
                    .chain(target_keys.bytes())
                    .all(|b| b.is_ascii_lowercase() || b == b'\'')
                {
                    return Err("invalid replay keys".into());
                }
                serde_json::to_writer(
                    &mut output,
                    &pool(
                        engine.as_mut().ok_or("dictionary required")?,
                        id,
                        &setup_keys,
                        &target_keys,
                    ),
                )?;
            }
        }
        writeln!(output)?;
    }
    output.flush()?;
    Ok(())
}

fn run() -> Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = std::env::args().skip(1).collect();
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
