//! SAPI apartment and payload ownership. No interfaces leave this thread.
use std::ffi::c_void;
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::time::Instant;

use windows::core::{IUnknown, Interface, GUID, PCWSTR, PWSTR};
use windows::Win32::Foundation::{HANDLE, HGLOBAL, WAIT_OBJECT_0, WAIT_TIMEOUT};
use windows::Win32::Media::{Audio::WAVEFORMATEX, Speech::*};
use windows::Win32::System::Com::{
    CoCreateInstance, CoInitializeEx, CoTaskMemFree, CoUninitialize,
    StructuredStorage::CreateStreamOnHGlobal, CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED,
    STREAM_SEEK_SET,
};
use windows::Win32::System::Threading::{CreateEventW, SetEvent, WaitForMultipleObjects};

use super::{SyntheticPcm, VoiceError, VoiceEvents, VoiceSession, Worker, WorkerEvent, WorkerMessage};

const TOKEN: &str =
    r"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Speech\Recognizers\Tokens\MS-2052-80-DESK";
const WAVE_FORMAT: GUID = GUID::from_u128(0xc31adbae_527f_4ff5_a230_f62bb61ff70c);

fn native<T>(value: windows::core::Result<T>) -> Result<T, VoiceError> {
    value.map_err(|error| {
        if error.code().0 == 0x80070005u32 as i32 {
            VoiceError::Permission
        } else {
            VoiceError::Native
        }
    })
}

// Only this OS synchronization capability is shared, never SAPI's borrowed event handle.
#[derive(Clone)]
pub(super) struct Cancellation(Arc<OwnedHandle>);
impl Cancellation {
    fn new() -> Result<Self, VoiceError> {
        let handle = native(unsafe { CreateEventW(None, true, false, PCWSTR::null()) })?;
        Ok(Self(Arc::new(unsafe {
            OwnedHandle::from_raw_handle(handle.0)
        })))
    }
    fn handle(&self) -> HANDLE {
        HANDLE(self.0.as_raw_handle())
    }
    pub(super) fn signal(&self) {
        // Valid event remains owned until both threads drop their Arc. A failed signal
        // cannot enable delivery; the serial epoch is already invalid and wait has a deadline.
        let _ = unsafe { SetEvent(self.handle()) };
    }
}

enum CaptureInput {
    Synthetic(SyntheticPcm),
    Microphone,
}

pub(super) fn spawn_synthetic(
    session: VoiceSession,
    pcm: SyntheticPcm,
    deadline: Instant,
    events: Arc<VoiceEvents>,
) -> Result<Worker, VoiceError> {
    spawn(session, CaptureInput::Synthetic(pcm), deadline, events)
}

pub(super) fn spawn_microphone(
    session: VoiceSession,
    deadline: Instant,
    events: Arc<VoiceEvents>,
) -> Result<Worker, VoiceError> {
    spawn(session, CaptureInput::Microphone, deadline, events)
}

fn spawn(
    session: VoiceSession,
    input: CaptureInput,
    deadline: Instant,
    events: Arc<VoiceEvents>,
) -> Result<Worker, VoiceError> {
    let cancel = Cancellation::new()?;
    let finish = Cancellation::new()?;
    let partial = Arc::new(Mutex::new(None));
    let partial_pending = Arc::new(AtomicBool::new(false));
    let worker_cancel = cancel.clone();
    let worker_finish = finish.clone();
    let worker_partial = partial.clone();
    let worker_partial_pending = partial_pending.clone();
    let microphone = matches!(input, CaptureInput::Microphone);
    let thread_name = if microphone {
        "lingxi-microphone-sapi"
    } else {
        "lingxi-synthetic-sapi"
    };
    let (send, messages) = mpsc::sync_channel(3);
    let thread = std::thread::Builder::new()
        .name(thread_name.into())
        .spawn(move || {
            let partial_send = send.clone();
            let started = || {
                let _ = send.try_send(WorkerMessage {
                    session,
                    event: WorkerEvent::Started,
                });
                events.notify();
            };
            let partial_event = |text| {
                *worker_partial
                    .lock()
                    .unwrap_or_else(|error| error.into_inner()) = Some(text);
                if !worker_partial_pending.swap(true, Ordering::AcqRel) {
                    if partial_send
                        .try_send(WorkerMessage {
                            session,
                            event: WorkerEvent::Partial(String::new()),
                        })
                        .is_err()
                    {
                        worker_partial_pending.store(false, Ordering::Release);
                    }
                }
                events.notify();
            };
            let result = match input {
                CaptureInput::Synthetic(pcm) => run(pcm, deadline, &worker_cancel, started),
                CaptureInput::Microphone => run_microphone(
                    deadline,
                    &worker_cancel,
                    &worker_finish,
                    started,
                    partial_event,
                ),
            };
            let _ = send.try_send(WorkerMessage {
                session,
                event: WorkerEvent::Stopped(result),
            });
            // Close senders before waking so the serial owner can release the worker.
            drop(partial_send);
            drop(send);
            events.notify();
        })
        .map_err(|_| VoiceError::Native)?;
    Ok(Worker {
        cancel,
        finish,
        partial,
        partial_pending,
        microphone,
        messages: Some(messages),
        thread,
    })
}

struct Apartment;
impl Drop for Apartment {
    fn drop(&mut self) {
        unsafe { CoUninitialize() };
        #[cfg(test)]
        eprintln!(
            "SAPI CoUninitialize owner={:?}",
            std::thread::current().id()
        );
    }
}

struct ComString(PWSTR);
impl Drop for ComString {
    fn drop(&mut self) {
        unsafe { CoTaskMemFree(Some(self.0 .0.cast())) };
    }
}
impl ComString {
    fn copy(&self, limit: usize) -> Result<String, VoiceError> {
        if self.0.is_null() {
            return Err(VoiceError::Native);
        }
        // SAPI owns a documented NUL-terminated string. Bound scanning/copying before UTF-8 allocation.
        let mut length = 0;
        while length <= limit {
            if unsafe { *self.0 .0.add(length) } == 0 {
                let text =
                    String::from_utf16(unsafe { std::slice::from_raw_parts(self.0 .0, length) })
                        .map_err(|_| VoiceError::Native)?;
                return if text.len() <= limit {
                    Ok(text)
                } else {
                    Err(VoiceError::TextLimit)
                };
            }
            length += 1;
        }
        Err(VoiceError::TextLimit)
    }
}

/// Matches SDK SpClearEvent: UNDEFINED is scalar (including EOS HRESULT),
/// TOKEN/OBJECT carry one owned IUnknown reference, POINTER/STRING use CoTaskMemFree.
/// An unknown numeric tag is a hard failure before interpretation. No allocator can
/// safely be inferred for malformed out-of-contract payloads; never guess/free one.
struct OwnedSpeechEvent(SPEVENT);
impl OwnedSpeechEvent {
    fn kind(&self) -> SPEVENTLPARAMTYPE {
        SPEVENTLPARAMTYPE(((self.0._bitfield as u32) >> 16) as i32)
    }
    fn validate(&self) -> Result<(), VoiceError> {
        match self.kind() {
            SPET_LPARAM_IS_UNDEFINED
            | SPET_LPARAM_IS_TOKEN
            | SPET_LPARAM_IS_OBJECT
            | SPET_LPARAM_IS_POINTER
            | SPET_LPARAM_IS_STRING => Ok(()),
            _ => Err(VoiceError::EventPayload),
        }
    }
    fn id(&self) -> SPEVENTENUM {
        SPEVENTENUM(self.0._bitfield & 0xffff)
    }
    fn text(&self) -> Result<String, VoiceError> {
        if self.kind() != SPET_LPARAM_IS_OBJECT || self.0.lParam.0 == 0 {
            return Err(VoiceError::EventPayload);
        }
        let raw = self.0.lParam.0 as *mut c_void;
        let object =
            unsafe { IUnknown::from_raw_borrowed(&raw) }.ok_or(VoiceError::EventPayload)?;
        let result = native(object.cast::<ISpRecoResult>())?;
        let mut text = ComString(PWSTR::null());
        native(unsafe { result.GetText(0, SPPR_ALL_ELEMENTS.0 as u32, true, &mut text.0, None) })?;
        text.copy(::ai::MAX_VOICE_TEXT_BYTES)
    }
}
impl Drop for OwnedSpeechEvent {
    fn drop(&mut self) {
        let raw = self.0.lParam.0 as *mut c_void;
        if raw.is_null() {
            return;
        }
        unsafe {
            match self.kind() {
                SPET_LPARAM_IS_TOKEN | SPET_LPARAM_IS_OBJECT => drop(IUnknown::from_raw(raw)),
                SPET_LPARAM_IS_POINTER | SPET_LPARAM_IS_STRING => CoTaskMemFree(Some(raw)),
                SPET_LPARAM_IS_UNDEFINED => {} // Not an allocation; never interpret as a pointer.
                _ => {} // validate hard-fails the session; invalid allocator is unknowable.
            }
        }
    }
}

fn next_event(context: &ISpRecoContext) -> Result<Option<OwnedSpeechEvent>, VoiceError> {
    let mut raw = SPEVENT::default();
    let mut count = 0;
    native(unsafe { context.GetEvents(1, &mut raw, &mut count) })?;
    if count == 0 {
        return Ok(None);
    }
    let event = OwnedSpeechEvent(raw);
    event.validate()?;
    Ok(Some(event))
}

struct InputStream {
    inner: ISpStream,
    closed: bool,
}
impl InputStream {
    fn close(&mut self) -> Result<(), VoiceError> {
        native(unsafe { self.inner.Close() })?;
        self.closed = true;
        Ok(())
    }
}
impl Drop for InputStream {
    fn drop(&mut self) {
        if !self.closed {
            let _ = self.close();
        }
    }
}

// Drop runs even on activation/event errors, before InputStream and Apartment drop.
struct MicrophoneInput {
    inner: ISpMMSysAudio,
    closed: bool,
}
impl MicrophoneInput {
    fn start(&self) -> Result<(), VoiceError> {
        native(unsafe { self.inner.SetState(SPAS_RUN, 0) })
    }

    fn stop(&self) -> Result<(), VoiceError> {
        native(unsafe { self.inner.SetState(SPAS_STOP, 0) })
    }

    fn close(&mut self) -> Result<(), VoiceError> {
        let stopped = unsafe { self.inner.SetState(SPAS_STOP, 0) };
        let closed = unsafe { self.inner.SetState(SPAS_CLOSED, 0) };
        self.closed = closed.is_ok();
        native(stopped)?;
        native(closed)
    }
}
impl Drop for MicrophoneInput {
    fn drop(&mut self) {
        if !self.closed {
            let _ = unsafe { self.inner.SetState(SPAS_STOP, 0) };
            let _ = unsafe { self.inner.SetState(SPAS_CLOSED, 0) };
            self.closed = true;
        }
    }
}

struct ActiveRecognizer {
    recognizer: ISpRecognizer,
    context: ISpRecoContext,
    grammar: ISpRecoGrammar,
    stopped: bool,
}
impl ActiveRecognizer {
    fn stop(&mut self) -> Result<(), VoiceError> {
        native(unsafe { self.recognizer.SetRecoState(SPRST_INACTIVE_WITH_PURGE) })?;
        #[cfg(test)]
        eprintln!("SAPI purge=OK owner={:?}", std::thread::current().id());
        for _ in 0..256 {
            if next_event(&self.context)?.is_none() {
                self.stopped = true;
                return Ok(());
            }
        }
        Err(VoiceError::EventPayload)
    }
}
impl Drop for ActiveRecognizer {
    fn drop(&mut self) {
        if !self.stopped {
            let _ = self.stop();
        }
    }
}

fn run(
    pcm: SyntheticPcm,
    deadline: Instant,
    cancel: &Cancellation,
    started: impl Fn(),
) -> Result<String, VoiceError> {
    native(unsafe { CoInitializeEx(None, COINIT_MULTITHREADED).ok() })?;
    let _apartment = Apartment;
    #[cfg(test)]
    eprintln!(
        "SAPI CoInitializeEx MTA owner={:?}",
        std::thread::current().id()
    );
    let base = native(unsafe { CreateStreamOnHGlobal(HGLOBAL::default(), true) })?;
    let bytes = pcm.0.len() as u32;
    let mut written = 0;
    native(unsafe {
        base.Write(pcm.0.as_ptr().cast(), bytes, Some(&mut written))
            .ok()
    })?;
    if written != bytes {
        return Err(VoiceError::Native);
    }
    native(unsafe { base.Seek(0, STREAM_SEEK_SET, None) })?;
    let mut stream = InputStream {
        inner: native(unsafe {
            CoCreateInstance::<_, ISpStream>(&SpStream, None, CLSCTX_INPROC_SERVER)
        })?,
        closed: false,
    };
    let format = WAVEFORMATEX {
        wFormatTag: 1,
        nChannels: 1,
        nSamplesPerSec: 22050,
        nAvgBytesPerSec: 44100,
        nBlockAlign: 2,
        wBitsPerSample: 16,
        cbSize: 0,
    };
    native(unsafe { stream.inner.SetBaseStream(&base, &WAVE_FORMAT, &format) })?;
    let recognizer: ISpRecognizer =
        native(unsafe { CoCreateInstance(&SpInprocRecognizer, None, CLSCTX_INPROC_SERVER) })?;
    let token: ISpObjectToken =
        native(unsafe { CoCreateInstance(&SpObjectToken, None, CLSCTX_INPROC_SERVER) })?;
    let token_id: Vec<u16> = TOKEN.encode_utf16().chain([0]).collect();
    native(unsafe { token.SetId(SPCAT_RECOGNIZERS, PCWSTR(token_id.as_ptr()), false) }).map_err(
        |e| {
            if e == VoiceError::Permission {
                e
            } else {
                VoiceError::RecognizerUnavailable
            }
        },
    )?;
    native(unsafe { recognizer.SetRecognizer(&token) }).map_err(|e| {
        if e == VoiceError::Permission {
            e
        } else {
            VoiceError::RecognizerUnavailable
        }
    })?;
    let selected = native(unsafe { recognizer.GetRecognizer() })?;
    let actual = ComString(native(unsafe { selected.GetId() })?).copy(1024)?;
    if actual != TOKEN {
        return Err(VoiceError::RecognizerUnavailable);
    }
    #[cfg(test)]
    eprintln!("SAPI exact token readback={actual}");
    native(unsafe { recognizer.SetInput(&stream.inner, true) })?;
    let context = native(unsafe { recognizer.CreateRecoContext() })?;
    native(unsafe { context.SetNotifyWin32Event() })?;
    let notify = unsafe { context.GetNotifyEventHandle() };
    if notify.is_invalid() {
        return Err(VoiceError::Native);
    }
    let interest = [
        SPEI_RESERVED1,
        SPEI_RESERVED2,
        SPEI_START_SR_STREAM,
        SPEI_RECOGNITION,
        SPEI_END_SR_STREAM,
    ]
    .into_iter()
    .fold(0, |mask, event| mask | (1u64 << event.0));
    native(unsafe { context.SetInterest(interest, interest) })?;
    let grammar = native(unsafe { context.CreateGrammar(1) })?;
    let mut active = ActiveRecognizer {
        recognizer,
        context,
        grammar,
        stopped: false,
    };
    native(unsafe { active.grammar.LoadDictation(PCWSTR::null(), SPLO_STATIC) })?;
    check_cancel_deadline(cancel, deadline)?;
    #[cfg(test)]
    eprintln!(
        "SAPI explicit in-memory PCM bytes={bytes}; SetInput before unseeded dictation activation"
    );
    native(unsafe { active.grammar.SetDictationState(SPRS_ACTIVE) })?;
    native(unsafe { active.recognizer.SetRecoState(SPRST_ACTIVE_ALWAYS) })?;
    let result = observe(&active, notify, cancel, deadline, started);
    #[cfg(test)]
    if let Err(error) = result {
        let mut state = SPRECOSTATE::default();
        eprintln!(
            "SAPI stop reason={error:?}; before purge state={:?}",
            unsafe { active.recognizer.GetRecoState(&mut state).map(|_| state.0) }
        );
    }
    let stopped = active.stop();
    drop(active);
    drop(selected);
    drop(token);
    // Explicit close failures must not become successful recognized finals.
    stream.close()?;
    drop(stream);
    drop(base);
    #[cfg(test)]
    eprintln!(
        "SAPI stream closed; COM objects released owner={:?}",
        std::thread::current().id()
    );
    stopped?;
    result
}

fn check_cancel_deadline(cancel: &Cancellation, deadline: Instant) -> Result<(), VoiceError> {
    if deadline <= Instant::now() {
        return Err(VoiceError::Deadline);
    }
    match unsafe { WaitForMultipleObjects(&[cancel.handle()], false, 0) } {
        WAIT_TIMEOUT => Ok(()),
        WAIT_OBJECT_0 => Err(VoiceError::Cancelled),
        _ => Err(VoiceError::Native),
    }
}

fn run_microphone(
    deadline: Instant,
    cancel: &Cancellation,
    finish: &Cancellation,
    started: impl Fn(),
    partial: impl FnMut(String),
) -> Result<String, VoiceError> {
    native(unsafe { CoInitializeEx(None, COINIT_MULTITHREADED).ok() })?;
    let _apartment = Apartment;
    let mut microphone = MicrophoneInput {
        inner: native(unsafe {
            CoCreateInstance::<_, ISpMMSysAudio>(&SpMMAudioIn, None, CLSCTX_INPROC_SERVER)
        })
        .map_err(|e| {
            if e == VoiceError::Permission {
                e
            } else {
                VoiceError::MicrophoneUnavailable
            }
        })?,
        closed: false,
    };
    let recognizer: ISpRecognizer =
        native(unsafe { CoCreateInstance(&SpInprocRecognizer, None, CLSCTX_INPROC_SERVER) })?;
    let token: ISpObjectToken =
        native(unsafe { CoCreateInstance(&SpObjectToken, None, CLSCTX_INPROC_SERVER) })?;
    let token_id: Vec<u16> = TOKEN.encode_utf16().chain([0]).collect();
    native(unsafe { token.SetId(SPCAT_RECOGNIZERS, PCWSTR(token_id.as_ptr()), false) }).map_err(
        |e| {
            if e == VoiceError::Permission {
                e
            } else {
                VoiceError::RecognizerUnavailable
            }
        },
    )?;
    native(unsafe { recognizer.SetRecognizer(&token) }).map_err(|e| {
        if e == VoiceError::Permission {
            e
        } else {
            VoiceError::RecognizerUnavailable
        }
    })?;
    let selected = native(unsafe { recognizer.GetRecognizer() })?;
    let actual = ComString(native(unsafe { selected.GetId() })?).copy(1024)?;
    if actual != TOKEN {
        return Err(VoiceError::RecognizerUnavailable);
    }
    native(unsafe { recognizer.SetInput(&microphone.inner, true) }).map_err(|e| {
        if e == VoiceError::Permission {
            e
        } else {
            VoiceError::MicrophoneUnavailable
        }
    })?;
    let context = native(unsafe { recognizer.CreateRecoContext() })?;
    native(unsafe { context.SetNotifyWin32Event() })?;
    let notify = unsafe { context.GetNotifyEventHandle() };
    if notify.is_invalid() {
        return Err(VoiceError::Native);
    }
    let interest = [
        SPEI_RESERVED1,
        SPEI_RESERVED2,
        SPEI_START_SR_STREAM,
        SPEI_HYPOTHESIS,
        SPEI_RECOGNITION,
        SPEI_END_SR_STREAM,
    ]
    .into_iter()
    .fold(0, |mask, event| mask | (1u64 << event.0));
    native(unsafe { context.SetInterest(interest, interest) })?;
    let grammar = native(unsafe { context.CreateGrammar(1) })?;
    let mut active = ActiveRecognizer {
        recognizer,
        context,
        grammar,
        stopped: false,
    };
    native(unsafe { active.grammar.LoadDictation(PCWSTR::null(), SPLO_STATIC) })?;
    check_cancel_deadline(cancel, deadline)?;
    native(unsafe { active.grammar.SetDictationState(SPRS_ACTIVE) })?;
    native(unsafe { active.recognizer.SetRecoState(SPRST_ACTIVE_ALWAYS) })?;
    microphone.start().map_err(|e| {
        if e == VoiceError::Permission {
            e
        } else {
            VoiceError::MicrophoneUnavailable
        }
    })?;
    let result = observe_microphone(
        &active,
        notify,
        cancel,
        finish,
        deadline,
        started,
        partial,
        &mut microphone,
    );
    let stopped = active.stop();
    drop(active);
    drop(selected);
    drop(token);
    microphone.close()?;
    drop(microphone);
    stopped?;
    result
}

#[cfg(test)]
mod ownership_tests {
    use super::*;
    use windows::Win32::Foundation::LPARAM;
    use windows::Win32::System::Com::CoTaskMemAlloc;

    #[test]
    fn unknown_tags_and_scalar_recognition_payloads_fail_closed() {
        let scalar = OwnedSpeechEvent(SPEVENT {
            _bitfield: SPEI_RECOGNITION.0,
            lParam: LPARAM(1),
            ..SPEVENT::default()
        });
        assert_eq!(scalar.text(), Err(VoiceError::EventPayload));
        let unknown = OwnedSpeechEvent(SPEVENT {
            _bitfield: SPEI_RECOGNITION.0 | (99 << 16),
            lParam: LPARAM(1),
            ..SPEVENT::default()
        });
        assert_eq!(unknown.validate(), Err(VoiceError::EventPayload));
        // Both must drop without treating the scalar value as a pointer/reference.
    }

    #[test]
    fn copied_com_string_is_bounded_before_delivery() {
        let allocation = unsafe { CoTaskMemAlloc(8) }.cast::<u16>();
        assert!(!allocation.is_null());
        unsafe {
            std::ptr::copy_nonoverlapping(
                [b'a' as u16, b'b' as u16, b'c' as u16, 0].as_ptr(),
                allocation,
                4,
            );
        }
        let text = ComString(PWSTR(allocation));
        assert_eq!(text.copy(2), Err(VoiceError::TextLimit));
        assert_eq!(text.copy(3).unwrap(), "abc");
    }
}

fn observe(
    active: &ActiveRecognizer,
    notify: HANDLE,
    cancel: &Cancellation,
    deadline: Instant,
    started: impl Fn(),
) -> Result<String, VoiceError> {
    let mut saw_start = false;
    let mut transcript = String::new();
    loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err(VoiceError::Deadline);
        }
        let wait_ms = remaining.as_millis().clamp(1, u32::MAX as u128 - 1) as u32;
        match unsafe { WaitForMultipleObjects(&[cancel.handle(), notify], false, wait_ms) } {
            WAIT_OBJECT_0 => {
                #[cfg(test)]
                eprintln!(
                    "SAPI cancellation wake after_start={saw_start} state={:?}",
                    unsafe {
                        let mut state = SPRECOSTATE::default();
                        active.recognizer.GetRecoState(&mut state).map(|_| state.0)
                    }
                );
                return Err(VoiceError::Cancelled);
            }
            WAIT_TIMEOUT => return Err(VoiceError::Deadline),
            value if value.0 == WAIT_OBJECT_0.0 + 1 => {}
            _ => return Err(VoiceError::Native),
        }
        // A bounded drain also checks cancellation/deadline between individual events.
        for _ in 0..256 {
            check_cancel_deadline(cancel, deadline)?;
            let Some(event) = next_event(&active.context)? else {
                break;
            };
            match event.id() {
                SPEI_START_SR_STREAM if !saw_start && event.kind() == SPET_LPARAM_IS_UNDEFINED => {
                    saw_start = true;
                    #[cfg(test)]
                    eprintln!("SAPI SPEI_START_SR_STREAM");
                    started();
                }
                SPEI_RECOGNITION if saw_start => {
                    let text = event.text()?;
                    if transcript.len() + text.len() > ::ai::MAX_VOICE_TEXT_BYTES {
                        return Err(VoiceError::TextLimit);
                    }
                    transcript.push_str(&text);
                }
                SPEI_END_SR_STREAM if saw_start && event.kind() == SPET_LPARAM_IS_UNDEFINED => {
                    #[cfg(test)]
                    eprintln!("SAPI SPEI_END_SR_STREAM");
                    // EOS lParam is an HRESULT, not an allocated pointer.
                    if (event.0.lParam.0 as i32) < 0 {
                        return Err(VoiceError::Native);
                    }
                    check_cancel_deadline(cancel, deadline)?;
                    return Ok(transcript);
                }
                _ => return Err(VoiceError::EventPayload),
            }
        }
    }
}

fn observe_microphone(
    active: &ActiveRecognizer,
    notify: HANDLE,
    cancel: &Cancellation,
    finish: &Cancellation,
    deadline: Instant,
    started: impl Fn(),
    mut partial: impl FnMut(String),
    microphone: &MicrophoneInput,
) -> Result<String, VoiceError> {
    let mut saw_start = false;
    let mut finishing = false;
    let mut transcript = String::new();
    loop {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            return Err(VoiceError::Deadline);
        }
        let wait_ms = remaining.as_millis().clamp(1, u32::MAX as u128 - 1) as u32;
        let mut handles = vec![cancel.handle()];
        if !finishing {
            handles.push(finish.handle());
        }
        handles.push(notify);
        let notify_index = handles.len() as u32 - 1;
        match unsafe { WaitForMultipleObjects(&handles, false, wait_ms) } {
            WAIT_OBJECT_0 => return Err(VoiceError::Cancelled),
            WAIT_TIMEOUT => return Err(VoiceError::Deadline),
            value if !finishing && value.0 == WAIT_OBJECT_0.0 + 1 => {
                microphone.stop()?;
                native(unsafe { active.recognizer.SetRecoState(SPRST_INACTIVE) })?;
                finishing = true;
                continue;
            }
            value if value.0 == WAIT_OBJECT_0.0 + notify_index => {}
            _ => return Err(VoiceError::Native),
        }
        for _ in 0..256 {
            check_cancel_deadline(cancel, deadline)?;
            let Some(event) = next_event(&active.context)? else {
                break;
            };
            match event.id() {
                SPEI_START_SR_STREAM if !saw_start && event.kind() == SPET_LPARAM_IS_UNDEFINED => {
                    saw_start = true;
                    started();
                }
                SPEI_HYPOTHESIS if saw_start => {
                    let text = event.text()?;
                    partial(text);
                }
                SPEI_RECOGNITION if saw_start => {
                    let text = event.text()?;
                    if transcript.len() + text.len() > ::ai::MAX_VOICE_TEXT_BYTES {
                        return Err(VoiceError::TextLimit);
                    }
                    transcript.push_str(&text);
                }
                SPEI_END_SR_STREAM if saw_start && event.kind() == SPET_LPARAM_IS_UNDEFINED => {
                    if (event.0.lParam.0 as i32) < 0 {
                        return Err(VoiceError::Native);
                    }
                    check_cancel_deadline(cancel, deadline)?;
                    return Ok(transcript);
                }
                _ => return Err(VoiceError::EventPayload),
            }
        }
    }
}
