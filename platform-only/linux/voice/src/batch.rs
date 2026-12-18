//! `transcribe --list`: batch evaluation over `key<TAB>wav` lines, writing the voice-eval JSONL
//! contract (`tools/voice-eval/voice_eval/report.py`): one row per item, then a summary line.
//! A failing item gets an `error` row and the batch continues.

use std::io::Write;
use std::path::Path;
use std::time::{Duration, Instant};

use serde_json::{Value, json};

use crate::session::{Recognizer, SAMPLE_RATE, clean};
use crate::wav;

const CHUNK: usize = SAMPLE_RATE / 10;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Pace {
    /// Audio is fed as fast as the recognizer accepts it (accuracy and RTF).
    Fast,
    /// Each 100 ms chunk is fed on the wall clock (latency).
    Realtime,
}

impl Pace {
    pub fn parse(raw: &str) -> Result<Self, String> {
        match raw {
            "fast" => Ok(Self::Fast),
            "realtime" => Ok(Self::Realtime),
            other => Err(format!("--pace must be fast or realtime, not {other}")),
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Self::Fast => "fast",
            Self::Realtime => "realtime",
        }
    }
}

/// Parses `key<TAB>path` lines; blank lines are ignored.
pub fn parse_list(text: &str) -> Result<Vec<(String, String)>, String> {
    text.lines()
        .enumerate()
        .filter(|(_, line)| !line.trim().is_empty())
        .map(|(n, line)| {
            line.split_once('\t')
                .map(|(k, p)| (k.to_owned(), p.to_owned()))
                .ok_or(format!("list line {}: expected key<TAB>path", n + 1))
        })
        .collect()
}

fn millis(d: Duration) -> u64 {
    u64::try_from(d.as_millis()).unwrap_or(u64::MAX)
}

/// Recognizes one utterance and returns its contract row (without `key`).
pub fn recognize<R: Recognizer>(
    recognizer: &R,
    samples: &[f32],
    hotwords: &[String],
    pace: Pace,
) -> Value {
    let mut busy = Duration::ZERO;
    let mut first_partial = None;
    let started = Instant::now();
    let stream = recognizer.begin(hotwords);
    let mut last_sent = started;
    for (index, chunk) in samples.chunks(CHUNK).enumerate() {
        if pace == Pace::Realtime {
            let due = started + Duration::from_millis(100 * index as u64);
            if let Some(wait) = due.checked_duration_since(Instant::now()) {
                std::thread::sleep(wait);
            }
        }
        last_sent = Instant::now();
        let partial = recognizer.accept(&stream, chunk);
        busy += last_sent.elapsed();
        if first_partial.is_none() && clean(&partial).is_some() {
            first_partial = Some(millis(Instant::now() - started));
        }
    }
    let finishing = Instant::now();
    let raw = recognizer.finish(stream);
    busy += finishing.elapsed();
    let text = clean(&raw);
    json!({
        "text": text.clone().unwrap_or_default(),
        "audio_ms": samples.len() * 1000 / SAMPLE_RATE,
        "compute_ms": millis(busy),
        "first_partial_ms": first_partial,
        "final_after_stop_ms": millis(last_sent.elapsed()),
        "error": if text.is_none() { Some("empty_result") } else { None },
    })
}

/// Runs every list item and writes one JSON row per item. Returns how many items failed.
pub fn run<R: Recognizer>(
    recognizer: &R,
    items: &[(String, String)],
    hotwords: &[String],
    pace: Pace,
    out: &mut impl Write,
) -> std::io::Result<usize> {
    let mut failed = 0;
    for (key, path) in items {
        let decoded = std::fs::read(Path::new(path))
            .map_err(|_| "read_failed")
            .and_then(|bytes| wav::decode(&bytes).map_err(|_| "wav_invalid"));
        let mut row = match decoded {
            Ok(samples) => recognize(recognizer, &samples, hotwords, pace),
            Err(code) => json!({
                "text": "", "audio_ms": 0, "compute_ms": 0, "first_partial_ms": null,
                "final_after_stop_ms": null, "error": code,
            }),
        };
        failed += usize::from(!row["error"].is_null());
        row["key"] = json!(key);
        writeln!(out, "{row}")?;
    }
    Ok(failed)
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Echo;

    impl Recognizer for Echo {
        type Stream = std::cell::Cell<usize>;

        fn begin(&self, _hotwords: &[String]) -> Self::Stream {
            std::cell::Cell::new(0)
        }

        fn accept(&self, stream: &Self::Stream, samples: &[f32]) -> String {
            stream.set(stream.get() + samples.len());
            if stream.get() >= CHUNK * 2 {
                "你 好".into()
            } else {
                String::new()
            }
        }

        fn finish(&self, stream: Self::Stream) -> String {
            if stream.get() == 0 {
                String::new()
            } else {
                "你 好".into()
            }
        }
    }

    fn wav_bytes(samples: usize) -> Vec<u8> {
        let data = (samples * 2) as u32;
        let mut out = Vec::new();
        out.extend_from_slice(b"RIFF");
        out.extend_from_slice(&(36 + data).to_le_bytes());
        out.extend_from_slice(b"WAVEfmt ");
        out.extend_from_slice(&16u32.to_le_bytes());
        out.extend_from_slice(&1u16.to_le_bytes());
        out.extend_from_slice(&1u16.to_le_bytes());
        out.extend_from_slice(&16_000u32.to_le_bytes());
        out.extend_from_slice(&32_000u32.to_le_bytes());
        out.extend_from_slice(&2u16.to_le_bytes());
        out.extend_from_slice(&16u16.to_le_bytes());
        out.extend_from_slice(b"data");
        out.extend_from_slice(&data.to_le_bytes());
        out.resize(out.len() + samples * 2, 0);
        out
    }

    #[test]
    fn parse_list_requires_tab() {
        assert_eq!(
            parse_list("spk1/a\t/x.wav\n\n"),
            Ok(vec![("spk1/a".into(), "/x.wav".into())])
        );
        assert!(parse_list("spk1/a /x.wav").is_err());
    }

    #[test]
    fn bad_item_gets_error_row_and_batch_continues() {
        let dir = std::env::temp_dir().join(format!("lingxi-voice-batch-{}", std::process::id()));
        std::fs::create_dir_all(&dir).ok();
        let good = dir.join("good.wav");
        std::fs::write(&good, wav_bytes(SAMPLE_RATE / 2)).ok();
        let items = vec![
            (
                "spk1/missing".to_owned(),
                dir.join("nope.wav").display().to_string(),
            ),
            ("spk1/good".to_owned(), good.display().to_string()),
        ];
        let mut out = Vec::new();
        let failed = run(&Echo, &items, &[], Pace::Fast, &mut out).ok();
        std::fs::remove_dir_all(&dir).ok();
        assert_eq!(failed, Some(1));
        let rows: Vec<Value> = String::from_utf8_lossy(&out)
            .lines()
            .filter_map(|l| serde_json::from_str(l).ok())
            .collect();
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0]["key"], "spk1/missing");
        assert_eq!(rows[0]["error"], "read_failed");
        assert_eq!(rows[1]["text"], "你好");
        assert!(rows[1]["error"].is_null());
        assert_eq!(rows[1]["audio_ms"], 500);
        assert!(rows[1]["first_partial_ms"].is_u64());
    }

    #[test]
    fn empty_result_is_an_error() {
        let row = recognize(&Echo, &[], &[], Pace::Fast);
        assert_eq!(row["error"], "empty_result");
        assert!(row["first_partial_ms"].is_null());
    }

    #[test]
    fn realtime_follows_the_wall_clock() {
        let started = Instant::now();
        let row = recognize(&Echo, &vec![0.0; CHUNK * 4], &[], Pace::Realtime);
        assert!(started.elapsed() >= Duration::from_millis(300));
        assert!(row["first_partial_ms"].as_u64().is_some_and(|ms| ms >= 100));
    }
}
