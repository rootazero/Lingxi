//! `lingxi-voice`: offline streaming dictation helper the Lingxi input method runs as a child.
//!
//! - `serve [--model DIR]`: JSON-lines session protocol on stdin/stdout (see `session`).
//! - `transcribe WAV [--model DIR] [--hotwords FILE]`: one offline recognition, for evaluation.
//! - `probe [--model DIR]`: reports the model the helper would use.
//!
//! Running out of process keeps a bad model or a recognizer crash from ever affecting
//! keyboard input.

// Off Linux only `probe` and the unit tests run; recognition paths are compiled but unused.
#![cfg_attr(not(target_os = "linux"), allow(dead_code))]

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
    };
    while let Some(arg) = raw.next() {
        match arg.as_str() {
            "--model" => args.model = Some(raw.next().ok_or("--model needs a directory")?.into()),
            "--hotwords" => {
                args.hotwords = Some(raw.next().ok_or("--hotwords needs a file")?.into())
            }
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
    let recognizer = match native::Sherpa::open(&model) {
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
    let Some(path) = &args.positional else {
        eprintln!("transcribe needs a WAV path");
        return ExitCode::from(64);
    };
    let read = |p: &Path| std::fs::read(p).map_err(|e| format!("{}: {e}", p.display()));
    let samples = match read(Path::new(path)).and_then(|b| wav::decode(&b)) {
        Ok(samples) => samples,
        Err(message) => {
            eprintln!("{message}");
            return ExitCode::from(65);
        }
    };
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
