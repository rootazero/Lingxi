//! Linux-only engines: sherpa-onnx streaming transducer (statically linked) and the
//! PulseAudio simple API (`libpulse0`), which PipeWire serves through pipewire-pulse.

use std::ffi::{c_char, c_int, c_void};
use std::path::Path;
use std::ptr::NonNull;
use std::sync::atomic::{AtomicBool, Ordering};

use sherpa_onnx::{OnlineRecognizer, OnlineRecognizerConfig, OnlineStream};

use crate::Decoding;
use crate::hotwords::Vocabulary;
use crate::model::Model;
use crate::session::{Capture, Failure, Recognizer, SAMPLE_RATE};

#[cfg(not(target_endian = "little"))]
compile_error!("the capture format below is little-endian f32");

/// Two threads measured fastest per core on the reference 4-core i3 (README).
const THREADS: i32 = 2;
/// Streaming encoders hold back look-ahead frames; without about 1.5 s of trailing silence
/// the last word is dropped (`散步[吧]`, `lazy do[g]`; README).
static TAIL: [f32; SAMPLE_RATE * 3 / 2] = [0.0; SAMPLE_RATE * 3 / 2];

pub struct Sherpa {
    engine: OnlineRecognizer,
    vocabulary: Vocabulary,
}

impl Sherpa {
    pub fn open(model: &Model) -> Result<Self, Failure> {
        Self::open_with(model, Decoding::Beam)
    }

    /// `Greedy` exists only for evaluation; the product always uses beam search.
    pub fn open_with(model: &Model, decoding: Decoding) -> Result<Self, Failure> {
        let invalid = Failure::new("model_preparation", "model_invalid");
        let tokens = std::fs::read_to_string(&model.tokens).map_err(|_| invalid)?;
        let path = |p: &Path| p.to_str().map(str::to_owned);
        let mut config = OnlineRecognizerConfig::default();
        config.model_config.transducer.encoder = path(&model.encoder);
        config.model_config.transducer.decoder = path(&model.decoder);
        config.model_config.transducer.joiner = path(&model.joiner);
        config.model_config.tokens = path(&model.tokens);
        config.model_config.num_threads = THREADS;
        config.model_config.provider = Some("cpu".into());
        // Hotwords need beam search; it costs about 15 ms per finalize over greedy (README).
        match decoding {
            Decoding::Beam => {
                config.decoding_method = Some("modified_beam_search".into());
                config.max_active_paths = 4;
            }
            Decoding::Greedy => config.decoding_method = Some("greedy_search".into()),
        }
        config.enable_endpoint = false;
        let engine = OnlineRecognizer::create(&config).ok_or(invalid)?;
        Ok(Self {
            engine,
            vocabulary: Vocabulary::parse(&tokens),
        })
    }

    fn decoded(&self, stream: &OnlineStream) -> String {
        while self.engine.is_ready(stream) {
            self.engine.decode(stream);
        }
        self.engine
            .get_result(stream)
            .map(|r| r.text)
            .unwrap_or_default()
    }
}

impl Recognizer for Sherpa {
    type Stream = OnlineStream;

    fn begin(&self, hotwords: &[String]) -> OnlineStream {
        let lines = self.vocabulary.encode(hotwords);
        if lines.is_empty() {
            self.engine.create_stream()
        } else {
            self.engine.create_stream_with_hotwords(&lines)
        }
    }

    fn accept(&self, stream: &OnlineStream, samples: &[f32]) -> String {
        stream.accept_waveform(SAMPLE_RATE as i32, samples);
        self.decoded(stream)
    }

    fn finish(&self, stream: OnlineStream) -> String {
        stream.accept_waveform(SAMPLE_RATE as i32, &TAIL);
        stream.input_finished();
        self.decoded(&stream)
    }
}

#[repr(C)]
struct SampleSpec {
    format: c_int,
    rate: u32,
    channels: u8,
}

#[repr(C)]
struct BufferAttr {
    maxlength: u32,
    tlength: u32,
    prebuf: u32,
    minreq: u32,
    fragsize: u32,
}

const PA_SAMPLE_FLOAT32LE: c_int = 5;
const PA_STREAM_RECORD: c_int = 2;
const CHUNK_SAMPLES: usize = 1_600; // 100 ms: bounds stop/cancel latency and partial cadence.

unsafe extern "C" {
    fn pa_simple_new(
        server: *const c_char,
        name: *const c_char,
        dir: c_int,
        dev: *const c_char,
        stream_name: *const c_char,
        spec: *const SampleSpec,
        map: *const c_void,
        attr: *const BufferAttr,
        error: *mut c_int,
    ) -> *mut c_void;
    fn pa_simple_read(
        stream: *mut c_void,
        data: *mut c_void,
        bytes: usize,
        error: *mut c_int,
    ) -> c_int;
    fn pa_simple_free(stream: *mut c_void);
}

/// Records from the default source; PulseAudio/PipeWire resample to 16 kHz mono f32.
pub struct Pulse;

struct Stream(NonNull<c_void>);

impl Drop for Stream {
    fn drop(&mut self) {
        // SAFETY: created by pa_simple_new and freed once.
        unsafe { pa_simple_free(self.0.as_ptr()) }
    }
}

impl Capture for Pulse {
    fn record(
        &self,
        stop: &AtomicBool,
        cancel: &AtomicBool,
        max_samples: usize,
        opened: &dyn Fn(),
        sink: &mut dyn FnMut(&[f32]),
    ) -> Result<(), Failure> {
        let unavailable = Failure::new("capture", "microphone_unavailable");
        let spec = SampleSpec {
            format: PA_SAMPLE_FLOAT32LE,
            rate: SAMPLE_RATE as u32,
            channels: 1,
        };
        let chunk_bytes = (CHUNK_SAMPLES * size_of::<f32>()) as u32;
        // maxlength stays at the server default (seconds of audio), so decoding a model
        // chunk between reads never drops input.
        let attr = BufferAttr {
            maxlength: u32::MAX,
            tlength: u32::MAX,
            prebuf: u32::MAX,
            minreq: u32::MAX,
            fragsize: chunk_bytes,
        };
        let mut error = 0;
        // SAFETY: every pointer refers to a live value for the duration of the call.
        let raw = unsafe {
            pa_simple_new(
                std::ptr::null(),
                c"Lingxi".as_ptr(),
                PA_STREAM_RECORD,
                std::ptr::null(),
                c"Dictation".as_ptr(),
                &spec,
                std::ptr::null(),
                &attr,
                &mut error,
            )
        };
        let stream = Stream(NonNull::new(raw).ok_or(unavailable)?);
        // pa_simple_new returns with the record stream connected; audio from here on is kept.
        if !cancel.load(Ordering::Relaxed) {
            opened();
        }
        let mut chunk = vec![0f32; CHUNK_SAMPLES];
        let mut heard = 0;
        while !stop.load(Ordering::Relaxed)
            && !cancel.load(Ordering::Relaxed)
            && heard < max_samples
        {
            // SAFETY: `chunk` holds exactly `chunk_bytes` writable bytes.
            let status = unsafe {
                pa_simple_read(
                    stream.0.as_ptr(),
                    chunk.as_mut_ptr().cast(),
                    chunk_bytes as usize,
                    &mut error,
                )
            };
            if status < 0 {
                return Err(unavailable);
            }
            let take = CHUNK_SAMPLES.min(max_samples - heard);
            sink(&chunk[..take]);
            heard += take;
        }
        Ok(())
    }
}
