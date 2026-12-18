//! `lingxi-voice`: offline streaming dictation helper the Lingxi input method runs as a child.
//!
//! - `serve [--model DIR]`: JSON-lines session protocol on stdin/stdout (see `session`).
//! - `transcribe WAV [--model DIR] [--hotwords FILE]`: one offline recognition, for evaluation.
//! - `transcribe --list FILE [--pace fast|realtime] [--decoding greedy|beam] [--name NAME]`:
//!   batch evaluation writing the `tools/voice-eval` JSONL contract (see `batch`).
//! - `probe [--model DIR]`: reports the model the helper would use.
//!
//! Running out of process keeps a bad model or a recognizer crash from ever affecting
//! keyboard input.

// Off Linux only `probe` and the unit tests run; recognition paths are compiled but unused.
#![cfg_attr(not(target_os = "linux"), allow(dead_code))]

mod batch;
mod hotwords;
mod model;
#[cfg(target_os = "linux")]
mod native;
mod session;
mod wav;

use std::path::{Path, PathBuf};
use std::process::ExitCode;

use serde_json::json;

use crate::model::Model;

const ENGINE: &str = "sherpa-onnx";

struct Args {
    command: String,
    positional: Option<String>,
    model: Option<PathBuf>,
    hotwords: Option<PathBuf>,
    list: Option<PathBuf>,
    pace: batch::Pace,
    decoding: Decoding,
    name: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Decoding {
    Greedy,
    Beam,
}

impl Decoding {
    fn parse(raw: &str) -> Result<Self, String> {
        match raw {
            "greedy" => Ok(Self::Greedy),
            "beam" => Ok(Self::Beam),
            other => Err(format!("--decoding must be greedy or beam, not {other}")),
        }
    }

    fn name(self) -> &'static str {
        match self {
            Self::Greedy => "greedy",
            Self::Beam => "beam",
        }
    }
}

fn parse(mut raw: impl Iterator<Item = String>) -> Result<Args, String> {
    let command = raw
        .next()
        .ok_or("usage: lingxi-voice serve|transcribe|probe [options]")?;
    let mut args = Args {
        command,
        positional: None,
        model: None,
        hotwords: None,
        list: None,
        pace: batch::Pace::Fast,
        decoding: Decoding::Beam,
        name: None,
    };
    while let Some(arg) = raw.next() {
        match arg.as_str() {
            "--model" => args.model = Some(raw.next().ok_or("--model needs a directory")?.into()),
            "--hotwords" => {
                args.hotwords = Some(raw.next().ok_or("--hotwords needs a file")?.into())
            }
            "--list" => args.list = Some(raw.next().ok_or("--list needs a file")?.into()),
            "--pace" => args.pace = batch::Pace::parse(&raw.next().ok_or("--pace needs a value")?)?,
            "--decoding" => {
                args.decoding = Decoding::parse(&raw.next().ok_or("--decoding needs a value")?)?
            }
            "--name" => args.name = Some(raw.next().ok_or("--name needs a value")?),
            other if !other.starts_with("--") && args.positional.is_none() => {
                args.positional = Some(other.into())
            }
            other => return Err(format!("unexpected argument {other}")),
        }
    }
    Ok(args)
}

fn env(key: &str) -> Option<String> {
    std::env::var(key).ok()
}

fn locate_model(explicit: Option<&Path>) -> Result<Model, PathBuf> {
    let explicit = explicit
        .map(Path::to_owned)
        .or_else(|| env("LINGXI_VOICE_MODEL").map(PathBuf::from));
    model::locate(explicit.as_deref(), model::models_dir(env).as_deref())
}

fn main() -> ExitCode {
    let args = match parse(std::env::args().skip(1)) {
        Ok(args) => args,
        Err(message) => {
            eprintln!("{message}");
            return ExitCode::from(64);
        }
    };
    let model = locate_model(args.model.as_deref());
    match args.command.as_str() {
        "probe" => {
            let report = match &model {
                Ok(found) => json!({ "model": found.dir, "engine": ENGINE }),
                Err(searched) => json!({ "model": null, "searched": searched }),
            };
            println!("{report}");
            ExitCode::from(u8::from(model.is_err()))
        }
        "serve" | "transcribe" => run_native(&args, model),
        other => {
            eprintln!("unknown command {other}");
            ExitCode::from(64)
        }
    }
}

#[cfg(not(target_os = "linux"))]
fn run_native(_args: &Args, _model: Result<Model, PathBuf>) -> ExitCode {
    eprintln!("recognition requires the Linux build");
    ExitCode::from(69)
}

#[cfg(target_os = "linux")]
fn run_native(args: &Args, model: Result<Model, PathBuf>) -> ExitCode {
    use session::{Event, Failure, Output, Recognizer};
    use std::sync::Arc;
    use std::time::Instant;

    let out = Output::new(std::io::stdout());
    let fail = |failure: Failure| {
        out.emit(&Event::Failed {
            session: None,
            failure,
        });
        ExitCode::from(2)
    };
    let Ok(model) = model else {
        return fail(Failure::new("model_preparation", "model_missing"));
    };
    let loaded = Instant::now();
    let recognizer = match native::Sherpa::open_with(&model, args.decoding) {
        Ok(recognizer) => recognizer,
        Err(failure) => return fail(failure),
    };
    let load_ms = loaded.elapsed().as_millis();
    if args.command == "serve" {
        out.emit(&Event::Ready {
            engine: ENGINE,
            model: model.name(),
        });
        session::serve(
            std::io::stdin().lock(),
            &out,
            Arc::new(native::Pulse),
            Arc::new(recognizer),
        );
        return ExitCode::SUCCESS;
    }
    let read = |p: &Path| std::fs::read(p).map_err(|e| format!("{}: {e}", p.display()));
    let hotwords: Vec<String> = match args.hotwords.as_deref().map(read).transpose() {
        Ok(bytes) => String::from_utf8_lossy(&bytes.unwrap_or_default())
            .lines()
            .map(str::to_owned)
            .collect(),
        Err(message) => {
            eprintln!("{message}");
            return ExitCode::from(66);
        }
    };
    if let Some(list) = &args.list {
        let items = match read(list).map(|b| String::from_utf8_lossy(&b).into_owned()) {
            Ok(text) => match batch::parse_list(&text) {
                Ok(items) => items,
                Err(message) => {
                    eprintln!("{message}");
                    return ExitCode::from(65);
                }
            },
            Err(message) => {
                eprintln!("{message}");
                return ExitCode::from(66);
            }
        };
        let idle_rss_kb = proc_status_kb("VmRSS");
        let stdout = std::io::stdout();
        let mut writer = std::io::BufWriter::new(stdout.lock());
        let name = args.name.clone().unwrap_or_else(|| {
            let hot = if hotwords.is_empty() { "" } else { "+hotwords" };
            format!("sherpa-{}-{}{hot}", model.name(), args.decoding.name())
        });
        let finished =
            batch::run(&recognizer, &items, &hotwords, args.pace, &mut writer).and_then(|failed| {
                let summary = json!({
                    "summary": true, "recognizer": name, "pace": args.pace.name(),
                    "load_ms": load_ms, "idle_rss_kb": idle_rss_kb,
                    "peak_rss_kb": proc_status_kb("VmHWM"), "model": model.name(),
                    "decoding": args.decoding.name(), "hotwords": hotwords.len(),
                    "items": items.len(), "failed": failed,
                });
                use std::io::Write;
                writeln!(writer, "{summary}")?;
                writer.flush()
            });
        return match finished {
            Ok(()) => ExitCode::SUCCESS,
            Err(error) => {
                eprintln!("{error}");
                ExitCode::from(74)
            }
        };
    }
    let Some(path) = &args.positional else {
        eprintln!("transcribe needs a WAV path or --list FILE");
        return ExitCode::from(64);
    };
    let samples = match read(Path::new(path)).and_then(|b| wav::decode(&b)) {
        Ok(samples) => samples,
        Err(message) => {
            eprintln!("{message}");
            return ExitCode::from(65);
        }
    };
    let started = Instant::now();
    let stream = recognizer.begin(&hotwords);
    for chunk in samples.chunks(session::SAMPLE_RATE / 10) {
        recognizer.accept(&stream, chunk);
    }
    let finishing = Instant::now();
    let raw = recognizer.finish(stream);
    let audio_ms = samples.len() * 1000 / session::SAMPLE_RATE;
    println!(
        "{}",
        json!({
            "text": session::clean(&raw), "raw": raw, "audio_ms": audio_ms,
            "compute_ms": started.elapsed().as_millis(),
            "finalize_ms": finishing.elapsed().as_millis(), "load_ms": load_ms,
        })
    );
    ExitCode::SUCCESS
}

/// Reads a `kB` field (`VmRSS`, `VmHWM`) from `/proc/self/status`; 0 when unavailable.
#[cfg(target_os = "linux")]
fn proc_status_kb(field: &str) -> u64 {
    std::fs::read_to_string("/proc/self/status")
        .ok()
        .and_then(|status| {
            status.lines().find_map(|line| {
                let rest = line.strip_prefix(field)?.strip_prefix(':')?;
                rest.split_whitespace().next()?.parse().ok()
            })
        })
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn args(raw: &[&str]) -> Result<Args, String> {
        parse(raw.iter().map(|s| (*s).to_owned()))
    }

    #[test]
    fn parse_accepts_list_pace_decoding() {
        let parsed = args(&[
            "transcribe",
            "--list",
            "items.tsv",
            "--pace",
            "realtime",
            "--decoding",
            "greedy",
            "--name",
            "x",
        ]);
        let Ok(parsed) = parsed else {
            panic!("parse failed");
        };
        assert_eq!(parsed.list, Some(PathBuf::from("items.tsv")));
        assert_eq!(parsed.pace, batch::Pace::Realtime);
        assert_eq!(parsed.decoding, Decoding::Greedy);
        assert_eq!(parsed.name.as_deref(), Some("x"));
        assert!(parsed.positional.is_none());
    }

    #[test]
    fn parse_defaults_keep_product_behavior() {
        let Ok(parsed) = args(&["transcribe", "a.wav"]) else {
            panic!("parse failed");
        };
        assert_eq!(parsed.decoding, Decoding::Beam);
        assert_eq!(parsed.pace, batch::Pace::Fast);
        assert_eq!(parsed.positional.as_deref(), Some("a.wav"));
    }

    #[test]
    fn parse_rejects_unknown_decoding() {
        assert!(args(&["transcribe", "--decoding", "viterbi"]).is_err());
        assert!(args(&["transcribe", "--pace", "slow"]).is_err());
    }
}
