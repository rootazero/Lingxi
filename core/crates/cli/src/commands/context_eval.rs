//! `lingxi context-eval`: measures how much committed left context changes the L1 first candidate.
//!
//! Each line of the set is one sentence split into chunks the way a user commits them:
//! `chunk chunk …<TAB>keys keys …` (space separated, one key run per chunk). Every chunk after the
//! first is typed twice: once on a cold engine and once after the previous chunks were committed
//! through the real selection path (`KeyEvent::Select` on the candidate whose text equals the
//! reference), so the engine's own `last_commit` carries the context. The report compares the two.
use std::io::Write;
use std::path::PathBuf;
use std::time::Instant;

use clap::Args;
use engine::{Engine, EngineConfig, Frame, InputScheme, KeyEvent};

use super::CommandResult;
use crate::tune;

#[derive(Args)]
pub struct Options {
    /// Chunked TSV: `chunk chunk …<TAB>keys keys …`; `#` lines are skipped.
    #[arg(long)]
    pub set: PathBuf,
    #[arg(long)]
    pub dict: PathBuf,
    #[arg(long)]
    pub domain: Option<PathBuf>,
    #[arg(long = "extension")]
    pub extensions: Vec<PathBuf>,
    #[arg(long, default_value = "quanpin")]
    pub scheme: String,
    #[arg(long = "tune")]
    pub tunes: Vec<String>,
    /// Write every chunk whose first candidate differs between the two runs, or is wrong in both.
    #[arg(long)]
    pub errors: Option<PathBuf>,
}

struct Sentence {
    line: usize,
    chunks: Vec<(String, String)>,
}

fn parse(src: &str) -> Result<Vec<Sentence>, String> {
    let mut out = Vec::new();
    for (index, raw) in src.lines().enumerate() {
        let line = index + 1;
        if raw.trim().is_empty() || raw.starts_with('#') {
            continue;
        }
        let (text, keys) = raw
            .split_once('\t')
            .ok_or_else(|| format!("line {line}: expected two tab-separated columns"))?;
        let texts: Vec<&str> = text.split(' ').collect();
        let keys: Vec<&str> = keys.trim_end().split(' ').collect();
        if texts.len() != keys.len() || texts.iter().chain(&keys).any(|part| part.is_empty()) {
            return Err(format!(
                "line {line}: chunk and key counts differ or a chunk is empty"
            ));
        }
        let chunks = texts
            .into_iter()
            .zip(keys)
            .map(|(t, k)| (t.to_owned(), k.to_owned()))
            .collect();
        out.push(Sentence { line, chunks });
    }
    Ok(out)
}

/// Types `keys` and returns the final frame; per-key latencies are appended to `latencies`.
fn type_keys(engine: &mut Engine, keys: &str, latencies: &mut Vec<u32>) -> Frame {
    let mut frame = Frame::default();
    for &key in keys.as_bytes() {
        let t0 = Instant::now();
        frame = engine.handle(KeyEvent::Char(key));
        latencies.push(t0.elapsed().as_micros().min(u128::from(u32::MAX)) as u32);
    }
    frame
}

fn first_full_span(engine: &Engine, frame: &Frame, keys: usize) -> String {
    frame
        .candidates
        .first()
        .filter(|candidate| usize::from(candidate.key_span) == keys)
        .map(|candidate| engine.resolve(&candidate.text).to_owned())
        .unwrap_or_default()
}

fn reference_index(engine: &Engine, frame: &Frame, text: &str, keys: usize) -> Option<usize> {
    frame.candidates.iter().position(|candidate| {
        usize::from(candidate.key_span) == keys && engine.resolve(&candidate.text) == text
    })
}

#[derive(Default)]
struct Tally {
    chunks: usize,
    cold_correct: usize,
    context_correct: usize,
    wins: usize,
    losses: usize,
    lost_context: usize,
}

fn percentile(sorted: &[u32], p: f64) -> u32 {
    if sorted.is_empty() {
        return 0;
    }
    let rank = ((p / 100.0) * sorted.len() as f64).ceil() as usize;
    sorted[rank.clamp(1, sorted.len()) - 1]
}

pub fn run(options: &Options) -> CommandResult {
    let scheme = InputScheme::by_name(&options.scheme)
        .filter(|scheme| !matches!(scheme, InputScheme::NineKey))
        .ok_or_else(|| format!("unknown or unsupported scheme `{}`", options.scheme))?;
    let config = tune::apply(EngineConfig::new(scheme), &options.tunes)?;
    let sentences = parse(&std::fs::read_to_string(&options.set)?)?;
    let open = || {
        super::base::open_with_extensions(
            &options.dict,
            options.domain.as_deref(),
            &options.extensions,
        )
    };
    let mut cold = Engine::new(open()?, config.clone());
    let mut warm = Engine::new(open()?, config);
    let mut errors = options
        .errors
        .as_ref()
        .map(std::fs::File::create)
        .transpose()?
        .map(std::io::BufWriter::new);
    if let Some(out) = errors.as_mut() {
        writeln!(out, "line\tprevious\treference\tkeys\tcold\tcontext")?;
    }
    let (mut tally, mut latencies, mut ignored) = (Tally::default(), Vec::new(), Vec::new());
    for sentence in &sentences {
        warm.reset();
        let mut has_context = false;
        for (position, (text, keys)) in sentence.chunks.iter().enumerate() {
            let frame = type_keys(&mut warm, keys, &mut latencies);
            let context = first_full_span(&warm, &frame, keys.len());
            if position > 0 {
                cold.reset();
                let cold_frame = type_keys(&mut cold, keys, &mut ignored);
                let baseline = first_full_span(&cold, &cold_frame, keys.len());
                tally.chunks += 1;
                tally.lost_context += usize::from(!has_context);
                let (c, w) = (baseline == *text, context == *text);
                tally.cold_correct += usize::from(c);
                tally.context_correct += usize::from(w);
                tally.wins += usize::from(w && !c);
                tally.losses += usize::from(c && !w);
                if let Some(out) = errors.as_mut().filter(|_| !(c && w)) {
                    let previous = &sentence.chunks[position - 1].0;
                    writeln!(
                        out,
                        "{}\t{previous}\t{text}\t{keys}\t{baseline}\t{context}",
                        sentence.line
                    )?;
                }
            }
            // Commit the reference through the real selection path so `last_commit` is genuine.
            has_context = match reference_index(&warm, &frame, text, keys.len()) {
                Some(index) => {
                    let committed = warm.handle(KeyEvent::Select(index as u32)).commit;
                    committed.is_some() && warm.keys().is_empty() && warm.last_commit().is_some()
                }
                None => false,
            };
            if !has_context {
                warm.reset();
            }
        }
    }
    latencies.sort_unstable();
    let pct = |n: usize| 100.0 * n as f64 / tally.chunks.max(1) as f64;
    println!(
        "context-eval: {} sentences, {} context chunks ({} without committed context)",
        sentences.len(),
        tally.chunks,
        tally.lost_context
    );
    println!(
        "top1 cold {:.2}% ({}) → context {:.2}% ({}); wins {} losses {}",
        pct(tally.cold_correct),
        tally.cold_correct,
        pct(tally.context_correct),
        tally.context_correct,
        tally.wins,
        tally.losses
    );
    println!(
        "key latency p50 {}µs p95 {}µs p99 {}µs",
        percentile(&latencies, 50.0),
        percentile(&latencies, 95.0),
        percentile(&latencies, 99.0)
    );
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::parse;

    #[test]
    fn parses_chunks_and_rejects_mismatched_counts() {
        let sets = parse("# c\n我 今天\two jintian\n").unwrap();
        assert_eq!(sets.len(), 1);
        assert_eq!(sets[0].line, 2);
        assert_eq!(sets[0].chunks[1], ("今天".to_owned(), "jintian".to_owned()));
        assert!(parse("我 今天\two\n").is_err());
        assert!(parse("我\t\n").is_err());
    }
}
