//! JSON-lines protocol between the input method and this helper, and the session runner.
//!
//! Every accepted `start` ends in exactly one terminal event: `final`, `failed` or `cancelled`.
//! Audio is recognized while it is captured and never stored; nothing outlives the session.

use std::io::{BufRead, Write};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::Instant;

use serde::{Deserialize, Serialize};

pub const SAMPLE_RATE: usize = 16_000;
/// Recording stops by itself after this long and is finished as if the user pressed stop.
pub const MAX_SAMPLES: usize = SAMPLE_RATE * 60;
/// Shorter takes are treated as accidental taps.
const MIN_SAMPLES: usize = SAMPLE_RATE * 3 / 10;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct Failure {
    pub stage: &'static str,
    pub code: &'static str,
}

impl Failure {
    pub const fn new(stage: &'static str, code: &'static str) -> Self {
        Self { stage, code }
    }
}

pub trait Capture: Send + Sync + 'static {
    /// Streams 16 kHz mono f32 to `chunk` until `stop`, `cancel` or `max_samples`. Calls
    /// `opened` once the microphone actually delivers audio, so the user is never told to
    /// speak early.
    fn record(
        &self,
        stop: &AtomicBool,
        cancel: &AtomicBool,
        max_samples: usize,
        opened: &dyn Fn(),
        chunk: &mut dyn FnMut(&[f32]),
    ) -> Result<(), Failure>;
}

pub trait Recognizer: Send + Sync + 'static {
    type Stream;
    /// Starts one utterance biased toward the user's `hotwords`.
    fn begin(&self, hotwords: &[String]) -> Self::Stream;
    /// Feeds audio and returns the text recognized so far.
    fn accept(&self, stream: &Self::Stream, samples: &[f32]) -> String;
    /// Flushes the model's look-ahead and returns the final text.
    fn finish(&self, stream: Self::Stream) -> String;
}

#[derive(Debug, Deserialize, PartialEq)]
#[serde(tag = "cmd", rename_all = "snake_case", deny_unknown_fields)]
pub enum Command {
    Start {
        #[serde(default)]
        hotwords: Vec<String>,
    },
    Stop,
    Cancel,
    Quit,
}

#[derive(Debug, Serialize, PartialEq)]
#[serde(tag = "event", rename_all = "snake_case")]
pub enum Event {
    Ready {
        engine: &'static str,
        model: String,
    },
    Listening {
        session: u64,
    },
    Partial {
        session: u64,
        text: String,
    },
    Recognizing {
        session: u64,
        audio_ms: u64,
    },
    Final {
        session: u64,
        text: String,
        audio_ms: u64,
        finalize_ms: u64,
    },
    Cancelled {
        session: u64,
    },
    Failed {
        session: Option<u64>,
        #[serde(flatten)]
        failure: Failure,
    },
}

pub struct Output<W>(Arc<Mutex<W>>);

impl<W> Clone for Output<W> {
    fn clone(&self) -> Self {
        Self(Arc::clone(&self.0))
    }
}

impl<W: Write> Output<W> {
    pub fn new(writer: W) -> Self {
        Self(Arc::new(Mutex::new(writer)))
    }

    pub fn emit(&self, event: &Event) {
        let mut writer = self.0.lock().unwrap_or_else(|e| e.into_inner());
        // A closed pipe means the input method is gone; the stdin EOF path ends the process.
        if let Ok(line) = serde_json::to_string(event) {
            let _ = writeln!(writer, "{line}").and_then(|()| writer.flush());
        }
    }

    #[cfg(test)]
    pub fn into_inner(self) -> Option<W> {
        Arc::into_inner(self.0).map(|m| m.into_inner().unwrap_or_else(|e| e.into_inner()))
    }
}

struct Active {
    session: u64,
    stop: Arc<AtomicBool>,
    cancel: Arc<AtomicBool>,
    /// Set just before the worker emits the session's terminal event, so a host that reacts
    /// to that event always finds the session over; `JoinHandle::is_finished` lags behind.
    done: Arc<AtomicBool>,
    worker: JoinHandle<()>,
}

impl Active {
    fn running(&self) -> bool {
        !self.done.load(Ordering::Acquire)
    }
}

/// Runs the protocol until `quit` or end of input, cancelling any session still running.
pub fn serve<C: Capture, R: Recognizer, W: Write + Send + 'static>(
    input: impl BufRead,
    out: &Output<W>,
    capture: Arc<C>,
    recognizer: Arc<R>,
) {
    let mut next_session = 0u64;
    let mut active: Option<Active> = None;
    for line in input.lines() {
        let Ok(line) = line else { break };
        if line.trim().is_empty() {
            continue;
        }
        match serde_json::from_str::<Command>(&line) {
            Err(_) => out.emit(&Event::Failed {
                session: None,
                failure: Failure::new("session", "bad_command"),
            }),
            Ok(Command::Quit) => break,
            Ok(Command::Start { hotwords }) => {
                if active.as_ref().is_some_and(Active::running) {
                    out.emit(&Event::Failed {
                        session: None,
                        failure: Failure::new("session", "busy"),
                    });
                    continue;
                }
                if let Some(ended) = active.take() {
                    // Already past its terminal event; this only reaps the thread.
                    let _ = ended.worker.join();
                }
                next_session += 1;
                active = Some(spawn(
                    next_session,
                    hotwords,
                    out.clone(),
                    Arc::clone(&capture),
                    Arc::clone(&recognizer),
                ));
            }
            Ok(Command::Stop) => match &active {
                Some(a) if a.running() => a.stop.store(true, Ordering::Relaxed),
                _ => out.emit(&Event::Failed {
                    session: None,
                    failure: Failure::new("session", "idle"),
                }),
            },
            Ok(Command::Cancel) => {
                if let Some(a) = active.take() {
                    cancel(a, out);
                }
            }
        }
    }
    if let Some(a) = active.take() {
        cancel(a, out);
    }
}

fn cancel<W: Write>(active: Active, out: &Output<W>) {
    let Active {
        session,
        cancel,
        done,
        worker,
        ..
    } = active;
    cancel.store(true, Ordering::Relaxed);
    // Panics abort the process (Cargo.toml), so a joined worker either emitted or was cancelled.
    let _ = worker.join();
    if !done.load(Ordering::Acquire) {
        out.emit(&Event::Cancelled { session });
    }
}

fn spawn<C: Capture, R: Recognizer, W: Write + Send + 'static>(
    session: u64,
    hotwords: Vec<String>,
    out: Output<W>,
    capture: Arc<C>,
    recognizer: Arc<R>,
) -> Active {
    let stop = Arc::new(AtomicBool::new(false));
    let cancel = Arc::new(AtomicBool::new(false));
    let done = Arc::new(AtomicBool::new(false));
    let (worker_stop, worker_cancel, worker_done) =
        (Arc::clone(&stop), Arc::clone(&cancel), Arc::clone(&done));
    let worker = std::thread::spawn(move || {
        let terminal = run(
            session,
            &hotwords,
            &*capture,
            &*recognizer,
            &worker_stop,
            &worker_cancel,
            |event| out.emit(&event),
        );
        // A cancelled session's `cancelled` comes from `cancel`, never from here, which keeps
        // exactly one terminal event per session.
        if let Some(event) = terminal
            && !worker_cancel.load(Ordering::Relaxed)
        {
            worker_done.store(true, Ordering::Release);
            out.emit(&event);
        }
    });
    Active {
        session,
        stop,
        cancel,
        done,
        worker,
    }
}

fn run<C: Capture, R: Recognizer>(
    session: u64,
    hotwords: &[String],
    capture: &C,
    recognizer: &R,
    stop: &AtomicBool,
    cancel: &AtomicBool,
    progress: impl Fn(Event),
) -> Option<Event> {
    let failed = |failure| {
        Some(Event::Failed {
            session: Some(session),
            failure,
        })
    };
    let stream = recognizer.begin(hotwords);
    let mut heard = 0usize;
    let mut shown = String::new();
    let opened = || progress(Event::Listening { session });
    let mut chunk = |samples: &[f32]| {
        heard += samples.len();
        if let Some(text) = clean(&recognizer.accept(&stream, samples))
            && text != shown
        {
            shown.clone_from(&text);
            progress(Event::Partial { session, text });
        }
    };
    let recorded = capture.record(stop, cancel, MAX_SAMPLES, &opened, &mut chunk);
    if cancel.load(Ordering::Relaxed) {
        return None;
    }
    if let Err(failure) = recorded {
        return failed(failure);
    }
    let audio_ms = (heard * 1000 / SAMPLE_RATE) as u64;
    if heard < MIN_SAMPLES {
        return failed(Failure::new("recognition", "no_speech"));
    }
    progress(Event::Recognizing { session, audio_ms });
    let started = Instant::now();
    let raw = recognizer.finish(stream);
    let finalize_ms = started.elapsed().as_millis() as u64;
    if cancel.load(Ordering::Relaxed) {
        return None;
    }
    match clean(&raw) {
        Some(text) => Some(Event::Final {
            session,
            text,
            audio_ms,
            finalize_ms,
        }),
        None => failed(Failure::new("recognition", "no_speech")),
    }
}

/// Trims the recognizer's text and removes the spaces it leaves between CJK characters and
/// after full-width punctuation (`很好， 我们` → `很好，我们`); spacing around Latin stays.
pub fn clean(raw: &str) -> Option<String> {
    let mut text = String::new();
    for word in raw.split_whitespace() {
        if needs_space(text.chars().last(), word.chars().next()) {
            text.push(' ');
        }
        text.push_str(word);
    }
    (!text.is_empty()).then_some(text)
}

fn needs_space(prev: Option<char>, next: Option<char>) -> bool {
    match (prev, next) {
        (Some(a), Some(b)) => !(is_wide(a) && (is_wide(b) || is_wide_punctuation(a))),
        _ => false,
    }
}

/// CJK ideographs, kana, Hangul and full-width forms, including CJK punctuation.
fn is_wide(c: char) -> bool {
    matches!(c as u32, 0x2E80..=0x9FFF | 0xAC00..=0xD7AF | 0xF900..=0xFAFF | 0xFF00..=0xFFEF)
}

fn is_wide_punctuation(c: char) -> bool {
    matches!(c as u32, 0x3000..=0x303F | 0xFF01..=0xFF0F | 0xFF1A..=0xFF20)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::mpsc;
    use std::time::Duration;

    fn tone(seconds: f32) -> Vec<f32> {
        (0..(SAMPLE_RATE as f32 * seconds) as usize)
            .map(|i| 0.1 * (i as f32 * 0.05).sin())
            .collect()
    }

    /// Streams `samples` in 100 ms chunks, then holds the session open until stop/cancel
    /// (or returns at once when `wait` is false).
    struct FakeCapture {
        samples: Vec<f32>,
        wait: bool,
        result: Option<Failure>,
    }

    impl Capture for FakeCapture {
        fn record(
            &self,
            stop: &AtomicBool,
            cancel: &AtomicBool,
            _max: usize,
            opened: &dyn Fn(),
            chunk: &mut dyn FnMut(&[f32]),
        ) -> Result<(), Failure> {
            if let Some(failure) = self.result {
                return Err(failure);
            }
            opened();
            for part in self.samples.chunks(SAMPLE_RATE / 10) {
                chunk(part);
            }
            while self.wait && !stop.load(Ordering::Relaxed) && !cancel.load(Ordering::Relaxed) {
                std::thread::sleep(Duration::from_millis(1));
            }
            Ok(())
        }
    }

    struct FakeRecognizer {
        partial: &'static str,
        text: &'static str,
        /// Finishing outlasts the paced cancel that follows `stop`.
        slow_finish: bool,
        seen: Option<mpsc::Sender<Vec<String>>>,
    }

    impl Recognizer for FakeRecognizer {
        type Stream = ();

        fn begin(&self, hotwords: &[String]) {
            if let Some(seen) = &self.seen {
                let _ = seen.send(hotwords.to_vec());
            }
        }

        fn accept(&self, (): &(), _samples: &[f32]) -> String {
            self.partial.to_owned()
        }

        fn finish(&self, (): ()) -> String {
            if self.slow_finish {
                std::thread::sleep(Duration::from_millis(200));
            }
            self.text.to_owned()
        }
    }

    fn events(values: &[serde_json::Value]) -> Vec<String> {
        values
            .iter()
            .map(|v| v["event"].as_str().unwrap_or("?").to_owned())
            .collect()
    }

    fn recognizer(text: &'static str) -> FakeRecognizer {
        FakeRecognizer {
            partial: "",
            text,
            slow_finish: false,
            seen: None,
        }
    }

    fn capture(samples: Vec<f32>) -> FakeCapture {
        FakeCapture {
            samples,
            wait: true,
            result: None,
        }
    }

    /// Lets the worker reach its blocking point before the next command arrives.
    struct Paced<'a>(std::vec::IntoIter<&'a str>);

    impl std::io::Read for Paced<'_> {
        fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
            std::thread::sleep(Duration::from_millis(30));
            match self.0.next() {
                Some(line) => {
                    let bytes = format!("{line}\n").into_bytes();
                    buf[..bytes.len()].copy_from_slice(&bytes);
                    Ok(bytes.len())
                }
                None => Ok(0),
            }
        }
    }

    /// Feeds one command per read with a pause, like an input method would.
    fn run_paced(
        lines: Vec<&str>,
        capture: FakeCapture,
        recognizer: FakeRecognizer,
    ) -> Vec<serde_json::Value> {
        let out = Output::new(Vec::new());
        let input = std::io::BufReader::new(Paced(lines.into_iter()));
        serve(input, &out, Arc::new(capture), Arc::new(recognizer));
        let bytes = out.into_inner().unwrap_or_default();
        String::from_utf8_lossy(&bytes)
            .lines()
            .map(|l| serde_json::from_str(l).unwrap_or_else(|e| panic!("{e}: {l}")))
            .collect()
    }

    const START_STOP_QUIT: [&str; 3] = [
        r#"{"cmd":"start"}"#,
        r#"{"cmd":"stop"}"#,
        r#"{"cmd":"quit"}"#,
    ];

    #[test]
    fn partials_stream_once_per_change_then_one_cleaned_final() {
        let rec = FakeRecognizer {
            partial: " 今天 ",
            ..recognizer("今天 天气很好， 我们 用 Rust 吧")
        };
        let values = run_paced(START_STOP_QUIT.to_vec(), capture(tone(1.0)), rec);
        assert_eq!(
            events(&values),
            ["listening", "partial", "recognizing", "final"],
            "ten chunks with the same text produce one partial"
        );
        assert_eq!(values[1]["text"], "今天");
        assert_eq!(values[2]["audio_ms"], 1000);
        assert_eq!(values[3]["text"], "今天天气很好，我们用 Rust 吧");
        assert_eq!(values[3]["audio_ms"], 1000);
    }

    /// Records output and forwards each write so the input side can react to events.
    struct Tee(Vec<u8>, mpsc::Sender<String>);

    impl Write for Tee {
        fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
            self.0.extend_from_slice(bytes);
            let _ = self.1.send(String::from_utf8_lossy(bytes).into_owned());
            Ok(bytes.len())
        }

        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    /// Sends `start` the instant the previous session's `final` is written, like a host
    /// that chains dictations.
    struct Chained {
        events: mpsc::Receiver<String>,
        sent: usize,
    }

    impl std::io::Read for Chained {
        fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
            if self.sent > 0 {
                while self.events.recv().is_ok_and(|e| !e.contains(r#""final""#)) {}
            }
            self.sent += 1;
            let line: &[u8] = if self.sent <= 20 {
                b"{\"cmd\":\"start\"}\n"
            } else {
                b""
            };
            buf[..line.len()].copy_from_slice(line);
            Ok(line.len())
        }
    }

    #[test]
    fn start_right_after_a_terminal_event_is_accepted() {
        let (tx, events) = mpsc::channel();
        let out = Output::new(Tee(Vec::new(), tx));
        let cap = FakeCapture {
            wait: false,
            ..capture(tone(0.5))
        };
        let input = std::io::BufReader::new(Chained { events, sent: 0 });
        serve(input, &out, Arc::new(cap), Arc::new(recognizer("好")));
        let bytes = out.into_inner().map(|t| t.0).unwrap_or_default();
        let text = String::from_utf8_lossy(&bytes);
        assert!(!text.contains("busy"), "{text}");
        assert_eq!(text.matches(r#""final""#).count(), 20);
    }

    #[test]
    fn hotwords_reach_the_recognizer() {
        let (seen, hotwords) = mpsc::channel();
        let rec = FakeRecognizer {
            seen: Some(seen),
            ..recognizer("x")
        };
        let cap = FakeCapture {
            wait: false,
            ..capture(tone(1.0))
        };
        run_paced(
            vec![
                r#"{"cmd":"start","hotwords":["灵犀","Rust"]}"#,
                r#"{"cmd":"quit"}"#,
            ],
            cap,
            rec,
        );
        assert_eq!(
            hotwords.recv().ok(),
            Some(vec!["灵犀".to_owned(), "Rust".to_owned()])
        );
    }

    #[test]
    fn cancel_while_listening_reports_cancelled_once() {
        let values = run_paced(
            vec![
                r#"{"cmd":"start"}"#,
                r#"{"cmd":"cancel"}"#,
                r#"{"cmd":"cancel"}"#,
            ],
            capture(tone(1.0)),
            recognizer("x"),
        );
        assert_eq!(events(&values), ["listening", "cancelled"]);
    }

    #[test]
    fn cancel_while_finishing_suppresses_final() {
        let rec = FakeRecognizer {
            slow_finish: true,
            ..recognizer("x")
        };
        let values = run_paced(
            vec![
                r#"{"cmd":"start"}"#,
                r#"{"cmd":"stop"}"#,
                r#"{"cmd":"cancel"}"#,
            ],
            capture(tone(1.0)),
            rec,
        );
        assert_eq!(events(&values), ["listening", "recognizing", "cancelled"]);
    }

    #[test]
    fn end_of_input_cancels_running_session() {
        let values = run_paced(
            vec![r#"{"cmd":"start"}"#],
            capture(tone(1.0)),
            recognizer("x"),
        );
        assert_eq!(events(&values), ["listening", "cancelled"]);
    }

    #[test]
    fn second_start_while_busy_is_rejected_and_first_session_continues() {
        let values = run_paced(
            vec![
                r#"{"cmd":"start"}"#,
                r#"{"cmd":"start"}"#,
                r#"{"cmd":"stop"}"#,
                r#"{"cmd":"quit"}"#,
            ],
            capture(tone(1.0)),
            recognizer("好"),
        );
        assert_eq!(
            events(&values),
            ["listening", "failed", "recognizing", "final"]
        );
        assert_eq!(values[1]["code"], "busy");
        assert_eq!(values[3]["session"], 1);
    }

    #[test]
    fn short_takes_and_empty_results_are_no_speech() {
        let values = run_paced(
            START_STOP_QUIT.to_vec(),
            capture(tone(0.2)),
            recognizer("好"),
        );
        assert_eq!(events(&values), ["listening", "failed"], "never finished");
        assert_eq!(values[1]["code"], "no_speech");
        let values = run_paced(
            START_STOP_QUIT.to_vec(),
            capture(vec![0.0; SAMPLE_RATE]),
            recognizer(" "),
        );
        assert_eq!(events(&values), ["listening", "recognizing", "failed"]);
        assert_eq!(values[2]["code"], "no_speech");
    }

    #[test]
    fn capture_failure_is_terminal_before_listening() {
        let cap = FakeCapture {
            result: Some(Failure::new("capture", "microphone_unavailable")),
            wait: false,
            samples: vec![],
        };
        let values = run_paced(
            vec![r#"{"cmd":"start"}"#, r#"{"cmd":"quit"}"#],
            cap,
            recognizer("x"),
        );
        assert_eq!(events(&values), ["failed"], "never told to speak");
        assert_eq!(
            (values[0]["stage"].as_str(), values[0]["code"].as_str()),
            (Some("capture"), Some("microphone_unavailable"))
        );
    }

    #[test]
    fn protocol_errors_do_not_start_sessions() {
        let values = run_paced(
            vec![
                "nope",
                r#"{"cmd":"stop"}"#,
                r#"{"cmd":"start","language":"zh"}"#,
                r#"{"cmd":"start","hotwords":"灵犀"}"#,
                "",
            ],
            capture(tone(1.0)),
            recognizer("x"),
        );
        let codes: Vec<_> = values
            .iter()
            .map(|v| v["code"].as_str().unwrap_or("?").to_owned())
            .collect();
        assert_eq!(codes, ["bad_command", "idle", "bad_command", "bad_command"]);
    }

    #[test]
    fn clean_joins_cjk_and_keeps_latin_spacing() {
        assert_eq!(
            clean(" The quick brown fox ").as_deref(),
            Some("The quick brown fox")
        );
        assert_eq!(
            clean("我用 Rust 写了一个 Linux 输入法").as_deref(),
            Some("我用 Rust 写了一个 Linux 输入法")
        );
        assert_eq!(
            clean("今天天气很好， 我们下午去公园散步吧").as_deref(),
            Some("今天天气很好，我们下午去公园散步吧")
        );
        assert_eq!(
            clean("我刚刚收到你的邮件。 Version 2").as_deref(),
            Some("我刚刚收到你的邮件。Version 2")
        );
        assert_eq!(clean(" \n "), None);
    }
}
