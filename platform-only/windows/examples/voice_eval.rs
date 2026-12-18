//! Batch evaluation of the product SAPI dictation path (same `VoiceOwner` and zh-CN recognizer).
//!
//!   cargo run --release --example voice_eval -- --list FILE [--name NAME]
//!
//! Reads `key<TAB>wav` lines (mono 22050 Hz PCM16 WAVs from `manifest derive --rate 22050`) and
//! writes the tools/voice-eval JSONL contract: one row per item, then a summary line. A failing
//! item gets an `error` row and the batch continues.
//!
//! Known limit: the synthetic input is one in-memory stream SAPI reads as fast as it can, so
//! there is no wall-clock pacing; `pace` is always `fast` and `first_partial_ms` is reference only.

use std::time::{Duration, Instant};

use serde_json::json;

#[cfg(windows)]
use lingxi_windows::ai::PrivacyFact;
#[cfg(windows)]
use lingxi_windows::voice::{SyntheticPcm, VoiceOwner};

/// Extracts the PCM payload of a mono 22050 Hz signed 16-bit WAV.
fn pcm_22050(bytes: &[u8]) -> Result<Vec<u8>, &'static str> {
    if bytes.len() < 12 || &bytes[..4] != b"RIFF" || &bytes[8..12] != b"WAVE" {
        return Err("wav_invalid");
    }
    let mut rest = &bytes[12..];
    let mut format_ok = false;
    while rest.len() >= 8 {
        let size = u32::from_le_bytes([rest[4], rest[5], rest[6], rest[7]]) as usize;
        let body = rest.get(8..8 + size).ok_or("wav_invalid")?;
        match &rest[..4] {
            b"fmt " => {
                format_ok = body.len() >= 16
                    && body[..4] == [1, 0, 1, 0]
                    && body[4..8] == 22_050u32.to_le_bytes()
                    && body[14..16] == [16, 0];
            }
            b"data" => {
                return if format_ok { Ok(body.to_vec()) } else { Err("wav_format") };
            }
            _ => {}
        }
        rest = rest.get(8 + size + size % 2..).unwrap_or(&[]);
    }
    Err("wav_invalid")
}

fn parse_args() -> Result<(String, String), String> {
    let mut list = None;
    let mut name = "windows-sapi".to_owned();
    let mut args = std::env::args().skip(1);
    while let Some(arg) = args.next() {
        let value = args.next().ok_or(format!("{arg} needs a value"))?;
        match arg.as_str() {
            "--list" => list = Some(value),
            "--name" => name = value,
            _ => return Err(format!("unexpected argument {arg}")),
        }
    }
    Ok((list.ok_or("--list FILE is required")?, name))
}

#[cfg(windows)]
mod memory {
    #[repr(C)]
    #[derive(Default)]
    struct Counters {
        cb: u32,
        page_faults: u32,
        peak_working_set: usize,
        working_set: usize,
        quota: [usize; 4],
        pagefile: usize,
        peak_pagefile: usize,
    }

    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn GetCurrentProcess() -> isize;
        fn K32GetProcessMemoryInfo(process: isize, counters: *mut Counters, cb: u32) -> i32;
    }

    /// (working set, peak working set) in KiB.
    pub fn kb() -> (usize, usize) {
        let mut counters = Counters {
            cb: std::mem::size_of::<Counters>() as u32,
            ..Counters::default()
        };
        // SAFETY: valid pseudo-handle and a correctly sized, writable PROCESS_MEMORY_COUNTERS.
        let ok = unsafe { K32GetProcessMemoryInfo(GetCurrentProcess(), &mut counters, counters.cb) };
        if ok == 0 {
            (0, 0)
        } else {
            (counters.working_set / 1024, counters.peak_working_set / 1024)
        }
    }
}

#[cfg(windows)]
fn recognize(owner: &mut VoiceOwner, id: u64, pcm: Vec<u8>, epoch: Instant) -> serde_json::Value {
    let ms = |t: Instant| t.duration_since(epoch).as_millis() as u64;
    let audio_ms = pcm.len() as u64 * 1000 / (22_050 * 2);
    let row = |text: &str, compute: u64, first: Option<u64>, error: Option<&str>| {
        json!({
            "text": text, "audio_ms": audio_ms, "compute_ms": compute,
            "first_partial_ms": first, "final_after_stop_ms": null, "error": error,
        })
    };
    let pcm = match SyntheticPcm::mono_22050_pcm16(pcm) {
        Ok(pcm) => pcm,
        Err(_) => return row("", 0, None, Some("pcm_invalid")),
    };
    let started = Instant::now();
    let deadline = started + Duration::from_millis(audio_ms + 30_000);
    let session = match owner.start_synthetic(id, PrivacyFact::KnownNonSensitive, pcm, deadline, ms(started)) {
        Ok(session) => session,
        Err(error) => return row("", 0, None, Some(&format!("start_{error:?}").to_lowercase())),
    };
    let elapsed = || started.elapsed().as_millis() as u64;
    let mut first_partial = None;
    let mut finishing = false;
    loop {
        let Some(update) = owner.event_update(session, ms(Instant::now())) else {
            return row("", elapsed(), first_partial, Some("session_lost"));
        };
        if first_partial.is_none() && !update.preview.partial().trim().is_empty() {
            first_partial = Some(elapsed());
        }
        match update.stage {
            // Finite input: finish waits for the stream's natural end, like the product.
            "capturing" if !finishing => {
                owner.finish(session, ms(Instant::now()));
                finishing = true;
                continue;
            }
            "completed" => break,
            "failed" | "cancelled" => {
                let code = update.error.map(|e| format!("{e:?}").to_lowercase());
                return row("", elapsed(), first_partial, Some(code.as_deref().unwrap_or("failed")));
            }
            _ => {}
        }
        let waited = owner
            .wait_for_event(session, update.generation)
            .and_then(|wait| wait.wait());
        if let Err(error) = waited {
            // A terminal state between sampling and waiting is picked up by the next update.
            if Instant::now() >= deadline {
                return row("", elapsed(), first_partial, Some(&format!("{error:?}").to_lowercase()));
            }
        }
    }
    let compute = elapsed();
    match owner.take_final(session) {
        Some(found) if !found.text.trim().is_empty() => row(found.text.trim(), compute, first_partial, None),
        _ => row("", compute, first_partial, Some("empty_result")),
    }
}

#[cfg(windows)]
fn main() -> std::process::ExitCode {
    use std::io::Write;
    let (list, name) = match parse_args() {
        Ok(args) => args,
        Err(message) => {
            eprintln!("{message}");
            return std::process::ExitCode::from(64);
        }
    };
    let Ok(text) = std::fs::read_to_string(&list) else {
        eprintln!("cannot read {list}");
        return std::process::ExitCode::from(66);
    };
    let items: Vec<(&str, &str)> = text
        .lines()
        .filter_map(|line| line.trim_end_matches('\r').split_once('\t'))
        .collect();
    let read = |path: &str| std::fs::read(path).map_err(|_| "read_failed").and_then(|b| pcm_22050(&b));
    let epoch = Instant::now();
    let mut owner = VoiceOwner::default();
    let mut next_id = 1;
    // Warm-up on the first item so `load_ms` covers recognizer load and is not charged to item one.
    if let Some(Ok(pcm)) = items.first().map(|(_, path)| read(path)) {
        recognize(&mut owner, next_id, pcm, epoch);
        next_id += 1;
    }
    let load_ms = epoch.elapsed().as_millis() as u64;
    let (idle_kb, _) = memory::kb();
    let stdout = std::io::stdout();
    let mut out = stdout.lock();
    let mut failed = 0;
    for (key, path) in &items {
        let mut row = match read(path) {
            Ok(pcm) => recognize(&mut owner, next_id, pcm, epoch),
            Err(code) => json!({
                "text": "", "audio_ms": 0, "compute_ms": 0, "first_partial_ms": null,
                "final_after_stop_ms": null, "error": code,
            }),
        };
        next_id += 1;
        failed += usize::from(!row["error"].is_null());
        row["key"] = json!(key);
        let _ = writeln!(out, "{row}");
    }
    let (_, peak_kb) = memory::kb();
    owner.dispose(epoch.elapsed().as_millis() as u64);
    let _ = writeln!(
        out,
        "{}",
        json!({
            "summary": true, "recognizer": name, "pace": "fast", "load_ms": load_ms,
            "idle_rss_kb": idle_kb, "peak_rss_kb": peak_kb, "engine": "sapi-inproc-zh-CN",
            "items": items.len(), "failed": failed,
        })
    );
    std::process::ExitCode::SUCCESS
}

#[cfg(not(windows))]
fn main() {
    let _ = (parse_args(), pcm_22050(&[]));
    eprintln!("voice_eval requires Windows (SAPI)");
}
