#![cfg(windows)]

#[cfg(test)]
#[path = "../tests/support/cloud_loopback.rs"]
mod cloud_loopback;
#[cfg(test)]
pub(crate) use cloud_loopback::with_cloud_loopback;

use crate::response_read::{after_read, PendingRead};
use std::collections::HashMap;
use std::ffi::c_void;
use std::ptr;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::{Arc, Condvar, Mutex, OnceLock};
use std::thread::{self, JoinHandle};

use windows::core::PCWSTR;
use windows::Win32::Networking::WinHttp::{
    WinHttpCloseHandle, WinHttpConnect, WinHttpOpen, WinHttpOpenRequest, WinHttpQueryHeaders,
    WinHttpReadData, WinHttpReceiveResponse, WinHttpSendRequest, WinHttpSetOption,
    WinHttpSetStatusCallback, WinHttpSetTimeouts, WINHTTP_ACCESS_TYPE_NO_PROXY,
    WINHTTP_CALLBACK_FLAG_ALL_NOTIFICATIONS, WINHTTP_CALLBACK_STATUS_HANDLE_CLOSING,
    WINHTTP_CALLBACK_STATUS_HEADERS_AVAILABLE, WINHTTP_CALLBACK_STATUS_READ_COMPLETE,
    WINHTTP_CALLBACK_STATUS_REQUEST_ERROR, WINHTTP_CALLBACK_STATUS_SENDREQUEST_COMPLETE,
    WINHTTP_FLAG_ASYNC, WINHTTP_FLAG_SECURE, WINHTTP_OPEN_REQUEST_FLAGS,
    WINHTTP_OPTION_CONTEXT_VALUE, WINHTTP_OPTION_REDIRECT_POLICY,
    WINHTTP_OPTION_REDIRECT_POLICY_NEVER, WINHTTP_QUERY_CONTENT_LENGTH, WINHTTP_QUERY_FLAG_NUMBER,
    WINHTTP_QUERY_RAW_HEADERS_CRLF, WINHTTP_QUERY_STATUS_CODE, WINHTTP_STATUS_CALLBACK,
};

pub const MAX_REQUEST_BODY_BYTES: usize = 16 * 1024;
pub const MAX_RESPONSE_BODY_BYTES: usize = 64 * 1024;
pub const MAX_RESPONSE_HEADER_BYTES: usize = 16 * 1024;
pub use crate::endpoint::{EndpointError, LocalEndpoint, MAX_ENDPOINT_BYTES};
const REQUEST_TIMEOUT_MS: i32 = 10_000;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HttpResponse {
    pub status_code: u32,
    pub body: Vec<u8>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TransportError {
    Endpoint(EndpointError),
    RequestBodyTooLarge,
    ResponseHeadersTooLarge,
    ResponseBodyTooLarge,
    Cancelled,
    InvalidReadCompletion,
    Setup(&'static str, u32),
    WinHttp(&'static str, u32),
    CallbackClosed,
    OwnerDisconnected,
    InvalidAuthorization,
}

impl From<EndpointError> for TransportError {
    fn from(error: EndpointError) -> Self {
        Self::Endpoint(error)
    }
}

pub struct AsyncRequest {
    command_tx: Sender<OwnerMessage>,
    result_rx: Receiver<Result<HttpResponse, TransportError>>,
    owner_done: Arc<OwnerCompletion>,
    join: Option<JoinHandle<()>>,
}

#[derive(Clone)]
pub struct AsyncCancellation {
    command_tx: Sender<OwnerMessage>,
    owner_done: Arc<OwnerCompletion>,
}

struct OwnerCompletion {
    cancelled: AtomicBool,
    result: Mutex<Option<Result<(), TransportError>>>,
    ready: Condvar,
}

impl OwnerCompletion {
    fn new() -> Self {
        Self {
            cancelled: AtomicBool::new(false),
            result: Mutex::new(None),
            ready: Condvar::new(),
        }
    }

    fn publish(&self, result: Result<(), TransportError>) {
        if let Ok(mut state) = self.result.lock() {
            if state.is_none() {
                *state = Some(result);
                self.ready.notify_all();
            }
        }
    }

    fn wait(&self) -> Result<(), TransportError> {
        let mut state = self
            .result
            .lock()
            .map_err(|_| TransportError::OwnerDisconnected)?;
        loop {
            if let Some(result) = state.as_ref() {
                return result.clone();
            }
            state = self
                .ready
                .wait(state)
                .map_err(|_| TransportError::OwnerDisconnected)?;
        }
    }
}

impl AsyncCancellation {
    pub fn cancel(&self) -> Result<(), TransportError> {
        self.owner_done.cancelled.store(true, Ordering::Release);
        let _ = self.command_tx.send(OwnerMessage::Cancel);
        Ok(())
    }

    pub fn wait_for_completion(&self) -> Result<(), TransportError> {
        self.owner_done.wait()
    }

    pub fn cancel_and_wait(&self) -> Result<(), TransportError> {
        self.cancel()?;
        self.wait_for_completion()
    }
}

impl crate::ai::AiRequestCancellation for AsyncCancellation {
    fn cancel(&self) -> Result<(), String> {
        AsyncCancellation::cancel(self).map_err(|_| "request cancellation failed".to_owned())
    }

    fn wait_for_completion(&self) -> Result<(), String> {
        AsyncCancellation::wait_for_completion(self)
            .map_err(|_| "request cancellation failed".to_owned())
    }
}

impl AsyncRequest {
    pub fn cancellation_handle(&self) -> AsyncCancellation {
        AsyncCancellation {
            command_tx: self.command_tx.clone(),
            owner_done: self.owner_done.clone(),
        }
    }

    pub fn cancel(&self) -> Result<(), TransportError> {
        self.owner_done.cancelled.store(true, Ordering::Release);
        self.command_tx
            .send(OwnerMessage::Cancel)
            .map_err(|_| TransportError::OwnerDisconnected)
    }

    pub fn wait(mut self) -> Result<HttpResponse, TransportError> {
        let result = self
            .result_rx
            .recv()
            .map_err(|_| TransportError::OwnerDisconnected)?;
        if let Some(join) = self.join.take() {
            let _ = join.join();
        }
        result
    }
}

impl Drop for AsyncRequest {
    fn drop(&mut self) {
        let _ = self.cancel();
    }
}

pub fn start_post(endpoint: &str, body: &[u8]) -> Result<AsyncRequest, TransportError> {
    start_owned_request(
        "POST",
        LocalEndpoint::parse(endpoint)?,
        body,
        request_headers(None)?,
        MAX_RESPONSE_BODY_BYTES,
    )
}

// Secret-bearing headers belong only to the request owner, never callback contexts or diagnostics.
fn request_headers(key: Option<&str>) -> Result<Vec<u16>, TransportError> {
    let mut headers = String::from("Content-Type: application/json\r\n");
    if let Some(key) = key {
        if !crate::ai::valid_cloud_key(key) {
            return Err(TransportError::InvalidAuthorization);
        }
        headers.push_str("Authorization: Bearer ");
        headers.push_str(key);
        headers.push_str("\r\n");
    }
    Ok(wide(&headers))
}

pub(crate) fn start_cloud_post(
    endpoint: &str,
    body: &[u8],
    key: &str,
) -> Result<AsyncRequest, TransportError> {
    let endpoint = LocalEndpoint::parse_cloud(endpoint)?;
    #[cfg(test)]
    let endpoint = cloud_loopback::project(endpoint);
    start_owned_request("POST", endpoint, body, request_headers(Some(key))?, MAX_RESPONSE_BODY_BYTES)
}

pub(crate) fn start_cloud_models(address: &str, key: &str) -> Result<AsyncRequest, TransportError> {
    let mut endpoint = LocalEndpoint::parse_cloud(address)?;
    let models = crate::ai::cloud_models_endpoint(address)
        .ok_or(TransportError::Endpoint(EndpointError::EmptyPath))?;
    endpoint.path = models[endpoint.origin().len()..].to_owned();
    #[cfg(test)]
    let endpoint = cloud_loopback::project(endpoint);
    start_owned_request("GET", endpoint, &[], request_headers(Some(key))?, crate::cloud_check::response_limit(true))
}

fn start_owned_request(
    method: &'static str,
    endpoint: LocalEndpoint,
    body: &[u8],
    headers: Vec<u16>,
    response_limit: usize,
) -> Result<AsyncRequest, TransportError> {
    if body.len() > MAX_REQUEST_BODY_BYTES {
        return Err(TransportError::RequestBodyTooLarge);
    }
    let body = body.to_vec();
    let (command_tx, command_rx) = mpsc::channel();
    let (result_tx, result_rx) = mpsc::channel();
    let owner_message_tx = command_tx.clone();
    let owner_done = Arc::new(OwnerCompletion::new());
    let owner_done_for_thread = owner_done.clone();
    let join = thread::Builder::new()
        .name("lingxi-winhttp-owner".to_owned())
        .spawn(move || {
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                run_owner(
                    &owner_done_for_thread,
                    response_limit,
                    method,
                    endpoint,
                    body,
                    headers,
                    owner_message_tx,
                    command_rx,
                    result_tx,
                );
            }));
            owner_done_for_thread.publish(match result {
                Ok(()) => Ok(()),
                Err(_) => Err(TransportError::OwnerDisconnected),
            });
        })
        .map_err(|_| TransportError::OwnerDisconnected)?;
    Ok(AsyncRequest {
        command_tx,
        result_rx,
        owner_done,
        join: Some(join),
    })
}

#[derive(Debug)]
enum OwnerMessage {
    Cancel,
    Event(Event),
}

#[derive(Debug)]
enum Event {
    SendComplete,
    HeadersAvailable,
    ReadComplete(Vec<u8>),
    ReadCompleteInvalid,
    RequestError(u32),
    HandleClosing,
    FrameReleased(FrameResource),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum FrameResource {
    None,
    ReadBuffer,
}

#[derive(Debug)]
struct LifecycleState {
    api_frames: usize,
    closing: bool,
    terminal: bool,
}

#[derive(Debug)]
struct Lifecycle {
    state: Mutex<LifecycleState>,
}

impl Lifecycle {
    fn new() -> Self {
        Self {
            state: Mutex::new(LifecycleState {
                api_frames: 0,
                closing: false,
                terminal: false,
            }),
        }
    }

    fn admit_api(&self) -> Option<ApiFrame<'_>> {
        let mut state = self.state.lock().ok()?;
        if state.closing {
            return None;
        }
        state.api_frames += 1;
        Some(ApiFrame { lifecycle: self })
    }

    fn admit_close_api(&self) -> Option<ApiFrame<'_>> {
        let mut state = self.state.lock().ok()?;
        if !state.closing {
            return None;
        }
        state.api_frames += 1;
        Some(ApiFrame { lifecycle: self })
    }

    fn begin_close(&self) -> bool {
        let Ok(mut state) = self.state.lock() else {
            return false;
        };
        if state.closing || state.api_frames != 0 {
            return false;
        }
        state.closing = true;
        true
    }

    fn observe_terminal(&self) {
        if let Ok(mut state) = self.state.lock() {
            state.terminal = true;
        }
    }

    fn can_reclaim(&self) -> bool {
        self.state
            .lock()
            .map(|state| state.terminal && state.api_frames == 0)
            .unwrap_or(false)
    }
}

struct ApiFrame<'a> {
    lifecycle: &'a Lifecycle,
}

impl Drop for ApiFrame<'_> {
    fn drop(&mut self) {
        if let Ok(mut state) = self.lifecycle.state.lock() {
            state.api_frames = state.api_frames.saturating_sub(1);
        }
    }
}

struct CallbackContext {
    events: Sender<OwnerMessage>,
    lifecycle: Lifecycle,
    terminal_sent: AtomicBool,
    read_capacity: AtomicUsize,
}

struct CallbackRegistryEntry {
    context: Arc<CallbackContext>,
    state: Mutex<CallbackRegistryEntryState>,
}

struct CallbackRegistryEntryState {
    callback_frames: usize,
    retired: bool,
}

// Tokens are never reused. Admission and retirement both hold the registry lock
// before any context is exposed, so even a callback paused before entry is safe.
static CALLBACK_REGISTRY: OnceLock<Mutex<HashMap<usize, Arc<CallbackRegistryEntry>>>> =
    OnceLock::new();
static NEXT_CALLBACK_TOKEN: AtomicUsize = AtomicUsize::new(1);

struct CallbackRegistry;

impl CallbackRegistry {
    fn map() -> &'static Mutex<HashMap<usize, Arc<CallbackRegistryEntry>>> {
        CALLBACK_REGISTRY.get_or_init(|| Mutex::new(HashMap::new()))
    }

    fn register(context: Arc<CallbackContext>) -> Result<usize, TransportError> {
        let token = NEXT_CALLBACK_TOKEN
            .try_update(Ordering::Relaxed, Ordering::Relaxed, |next| {
                next.checked_add(1).filter(|_| next != 0)
            })
            .map_err(|_| TransportError::Setup("callback token exhausted", u32::MAX))?;
        let entry = Arc::new(CallbackRegistryEntry {
            context,
            state: Mutex::new(CallbackRegistryEntryState {
                callback_frames: 0,
                retired: false,
            }),
        });
        let mut registry = Self::map()
            .lock()
            .map_err(|_| TransportError::Setup("callback registry poisoned", u32::MAX))?;
        if registry.insert(token, entry).is_some() {
            return Err(TransportError::Setup("callback token collision", u32::MAX));
        }
        Ok(token)
    }

    fn admit(token: usize) -> Option<CallbackFrame> {
        let registry = Self::map().lock().ok()?;
        let entry = registry.get(&token)?.clone();
        let mut state = entry.state.lock().ok()?;
        if state.retired || state.callback_frames == usize::MAX {
            return None;
        }
        state.callback_frames += 1;
        let context = entry.context.clone();
        drop(state);
        drop(registry);
        Some(CallbackFrame {
            entry,
            context,
            resource: FrameResource::None,
        })
    }

    fn mark_terminal(token: usize) -> bool {
        let registry = match Self::map().lock() {
            Ok(registry) => registry,
            Err(_) => return false,
        };
        let Some(entry) = registry.get(&token) else {
            return false;
        };
        let Ok(mut state) = entry.state.lock() else {
            return false;
        };
        state.retired = true;
        true
    }

    fn can_reclaim(token: usize) -> bool {
        let registry = match Self::map().lock() {
            Ok(registry) => registry,
            Err(_) => return false,
        };
        let Some(entry) = registry.get(&token) else {
            return true;
        };
        entry
            .state
            .lock()
            .map(|state| state.retired && state.callback_frames == 0)
            .unwrap_or(false)
    }

    fn remove_if_reclaimable(token: usize) -> bool {
        let mut registry = match Self::map().lock() {
            Ok(registry) => registry,
            Err(_) => return false,
        };
        let Some(entry) = registry.get(&token) else {
            return true;
        };
        let reclaimable = entry
            .state
            .lock()
            .map(|state| state.retired && state.callback_frames == 0)
            .unwrap_or(false);
        if reclaimable {
            registry.remove(&token);
        }
        reclaimable
    }

    fn unregister(token: usize) {
        if let Ok(mut registry) = Self::map().lock() {
            registry.remove(&token);
        }
    }
}

struct CallbackFrame {
    entry: Arc<CallbackRegistryEntry>,
    context: Arc<CallbackContext>,
    resource: FrameResource,
}

impl CallbackFrame {
    fn with_resource(mut self, resource: FrameResource) -> Self {
        self.resource = resource;
        self
    }
}

struct Owner {
    endpoint: LocalEndpoint,
    request_body: Vec<u8>,
    request_headers: Vec<u16>,
    events: Receiver<OwnerMessage>,
    result_tx: Sender<Result<HttpResponse, TransportError>>,
    session: *mut c_void,
    connect: *mut c_void,
    request: *mut c_void,
    context: Option<Arc<CallbackContext>>,
    registration_token: Option<usize>,
    status_code: Option<u32>,
    content_length: Option<usize>,
    response_limit: usize,
    response_body: Vec<u8>,
    read_buffer: Option<Vec<u8>>,
    pending_read: Option<PendingRead>,
    close_error: Option<TransportError>,
    cancelled: bool,
    result_sent: bool,
}

fn run_owner(
    completion: &OwnerCompletion,
    response_limit: usize,
    method: &'static str,
    endpoint: LocalEndpoint,
    body: Vec<u8>,
    headers: Vec<u16>,
    message_tx: Sender<OwnerMessage>,
    message_rx: Receiver<OwnerMessage>,
    result_tx: Sender<Result<HttpResponse, TransportError>>,
) {
    let setup = Owner::setup(
        completion,
        response_limit,
        method,
        endpoint,
        body,
        headers,
        message_tx,
        message_rx,
        result_tx.clone(),
    );
    let mut owner = match setup {
        Ok(owner) => owner,
        Err(error) => {
            let _ = result_tx.send(Err(error));
            return;
        }
    };
    owner.run();
}

impl Owner {
    fn setup(
        completion: &OwnerCompletion,
        response_limit: usize,
        method: &str,
        endpoint: LocalEndpoint,
        body: Vec<u8>,
        headers: Vec<u16>,
        message_tx: Sender<OwnerMessage>,
        message_rx: Receiver<OwnerMessage>,
        result_tx: Sender<Result<HttpResponse, TransportError>>,
    ) -> Result<Self, TransportError> {
        let agent = wide("Lingxi-WinHttp/1.0");
        // WinHTTP requires brackets around an IPv6 literal server name.
        let server_name = if endpoint.host.contains(':') {
            format!("[{}]", endpoint.host)
        } else {
            endpoint.host.clone()
        };
        let host = wide(&server_name);
        let method = wide(method);
        let path = wide(&endpoint.path);
        let session = unsafe {
            WinHttpOpen(
                PCWSTR(agent.as_ptr()),
                WINHTTP_ACCESS_TYPE_NO_PROXY,
                PCWSTR::null(),
                PCWSTR::null(),
                WINHTTP_FLAG_ASYNC,
            )
        };
        if session.is_null() {
            return Err(TransportError::Setup("WinHttpOpen", last_error_code()));
        }
        let mut owner = Self {
            endpoint,
            request_body: body,
            request_headers: headers,
            events: message_rx,
            result_tx,
            session,
            connect: ptr::null_mut(),
            request: ptr::null_mut(),
            context: None,
            registration_token: None,
            status_code: None,
            content_length: None,
            response_limit,
            response_body: Vec::new(),
            read_buffer: None,
            pending_read: None,
            close_error: None,
            cancelled: false,
            result_sent: false,
        };
        if let Err(error) = unsafe {
            WinHttpSetTimeouts(
                owner.session,
                REQUEST_TIMEOUT_MS,
                REQUEST_TIMEOUT_MS,
                REQUEST_TIMEOUT_MS,
                REQUEST_TIMEOUT_MS,
            )
        } {
            owner.close_parents();
            return Err(TransportError::Setup(
                "WinHttpSetTimeouts",
                error_code(&error),
            ));
        }
        owner.connect =
            unsafe { WinHttpConnect(owner.session, PCWSTR(host.as_ptr()), owner.endpoint.port, 0) };
        if owner.connect.is_null() {
            owner.close_parents();
            return Err(TransportError::Setup("WinHttpConnect", last_error_code()));
        }
        owner.request = unsafe {
            WinHttpOpenRequest(
                owner.connect,
                PCWSTR(method.as_ptr()),
                PCWSTR(path.as_ptr()),
                PCWSTR::null(),
                PCWSTR::null(),
                ptr::null(),
                if owner.endpoint.secure {
                    WINHTTP_FLAG_SECURE
                } else {
                    WINHTTP_OPEN_REQUEST_FLAGS(0)
                },
            )
        };
        if owner.request.is_null() {
            owner.close_parents();
            return Err(TransportError::Setup(
                "WinHttpOpenRequest",
                last_error_code(),
            ));
        }
        let context = Arc::new(CallbackContext {
            events: message_tx,
            lifecycle: Lifecycle::new(),
            terminal_sent: AtomicBool::new(false),
            read_capacity: AtomicUsize::new(0),
        });
        let token = CallbackRegistry::register(context.clone())?;
        owner.context = Some(context);
        owner.registration_token = Some(token);
        let context_bytes = token.to_ne_bytes();
        if let Err(error) = unsafe {
            WinHttpSetOption(
                Some(owner.request as *const c_void),
                WINHTTP_OPTION_CONTEXT_VALUE,
                Some(&context_bytes),
            )
        } {
            let token = owner.registration_token.take().expect("callback token");
            CallbackRegistry::unregister(token);
            owner.context = None;
            owner.close_handles();
            return Err(TransportError::Setup(
                "WinHttpSetOption(context)",
                error_code(&error),
            ));
        }
        let callback_result = unsafe {
            WinHttpSetStatusCallback(
                owner.request,
                Some(status_callback),
                WINHTTP_CALLBACK_FLAG_ALL_NOTIFICATIONS,
                0,
            )
        };
        owner.finish_callback_registration(callback_result)?;
        let redirect_policy = WINHTTP_OPTION_REDIRECT_POLICY_NEVER.to_ne_bytes();
        if let Err(error) = unsafe {
            WinHttpSetOption(
                Some(owner.request as *const c_void),
                WINHTTP_OPTION_REDIRECT_POLICY,
                Some(&redirect_policy),
            )
        } {
            owner.close_with_error(TransportError::Setup(
                "WinHttpSetOption(redirect policy)",
                error_code(&error),
            ));
            return Ok(owner);
        }
        let body_ptr = if owner.request_body.is_empty() {
            None
        } else {
            Some(owner.request_body.as_ptr().cast::<c_void>())
        };
        let send_result = {
            let _frame = owner
                .context
                .as_ref()
                .and_then(|context| context.lifecycle.admit_api())
                .ok_or(TransportError::CallbackClosed)?;
            #[cfg(test)]
            tests::pause_before_send(owner.endpoint.port);
            if completion.cancelled.load(Ordering::Acquire) {
                drop(_frame);
                owner.cancel();
                return Ok(owner);
            }
            unsafe {
                WinHttpSendRequest(
                    owner.request,
                    Some(&owner.request_headers[..owner.request_headers.len() - 1]),
                    body_ptr,
                    owner.request_body.len() as u32,
                    owner.request_body.len() as u32,
                    0,
                )
            }
        };
        if let Err(error) = send_result {
            if !is_pending(&error) {
                owner.close_with_error(TransportError::WinHttp(
                    "WinHttpSendRequest",
                    error_code(&error),
                ));
            }
        }
        Ok(owner)
    }

    fn finish_callback_registration(
        &mut self,
        callback: WINHTTP_STATUS_CALLBACK,
    ) -> Result<(), TransportError> {
        // The windows crate omits WINHTTP_INVALID_STATUS_CALLBACK, the (function pointer)-1 sentinel.
        if callback.is_some_and(|callback| callback as usize == usize::MAX) {
            let error_code = last_error_code();
            let token = self.registration_token.take().expect("callback token");
            CallbackRegistry::unregister(token);
            self.context = None;
            self.close_handles();
            return Err(TransportError::Setup(
                "WinHttpSetStatusCallback",
                error_code,
            ));
        }
        Ok(())
    }

    fn run(&mut self) {
        loop {
            if self.maybe_finish() {
                return;
            }
            match self.events.recv() {
                Ok(message) => self.handle_message(message),
                Err(_) => {
                    self.close_with_error(TransportError::OwnerDisconnected);
                    if self.context_is_reclaimable() {
                        self.send_result();
                        return;
                    }
                }
            }
        }
    }

    fn handle_message(&mut self, message: OwnerMessage) {
        match message {
            OwnerMessage::Cancel => self.cancel(),
            OwnerMessage::Event(event) => self.handle_event(event),
        }
    }

    fn handle_event(&mut self, event: Event) {
        match event {
            Event::SendComplete => self.receive_response(),
            Event::HeadersAvailable => self.headers_available(),
            Event::ReadComplete(bytes) => self.read_complete(bytes),
            Event::ReadCompleteInvalid => {
                self.close_with_error(TransportError::InvalidReadCompletion)
            }
            Event::RequestError(code) => {
                if !self.cancelled {
                    self.close_with_error(TransportError::WinHttp("WinHttp request", code));
                }
            }
            Event::HandleClosing => {}
            Event::FrameReleased(resource) => {
                if resource == FrameResource::ReadBuffer {
                    if let Some(context) = self.context.as_ref() {
                        context.read_capacity.store(0, Ordering::Release);
                    }
                    self.read_buffer = None;
                    if let Some(action) = self.pending_read.take() {
                        match action {
                            PendingRead::CloseSuccess => self.close_request(),
                            PendingRead::TooLarge => {
                                self.close_with_error(TransportError::ResponseBodyTooLarge)
                            }
                            PendingRead::ReadAgain => self.issue_read(),
                        }
                    }
                }
            }
        }
    }

    fn receive_response(&mut self) {
        let Some(context) = self.context.as_ref() else {
            return;
        };
        let Some(_frame) = context.lifecycle.admit_api() else {
            return;
        };
        let result = unsafe { WinHttpReceiveResponse(self.request, ptr::null_mut()) };
        drop(_frame);
        if let Err(error) = result {
            if !is_pending(&error) {
                self.close_with_error(TransportError::WinHttp(
                    "WinHttpReceiveResponse",
                    error_code(&error),
                ));
            }
        }
    }

    fn headers_available(&mut self) {
        let status_code = match self.query_u32(WINHTTP_QUERY_STATUS_CODE) {
            Ok(status) => status,
            Err(error) => {
                self.close_with_error(error);
                return;
            }
        };
        if let Err(error) = self.check_header_cap() {
            self.status_code = Some(status_code);
            self.close_with_error(error);
            return;
        }
        let content_length = self.query_u32(WINHTTP_QUERY_CONTENT_LENGTH).ok();
        self.status_code = Some(status_code);
        self.content_length = content_length.map(|value| value as usize);
        if self.content_length == Some(0) {
            self.close_request();
        } else if self
            .content_length
            .is_some_and(|length| length > self.response_limit)
        {
            self.close_with_error(TransportError::ResponseBodyTooLarge);
        } else {
            self.issue_read();
        }
    }

    fn issue_read(&mut self) {
        let remaining = self.response_limit.saturating_sub(self.response_body.len());
        // Without Content-Length only EOF distinguishes an exact fit from overflow.
        let buffer = vec![0u8; remaining.clamp(1, 16 * 1024)];
        let pointer = buffer.as_ptr() as *mut c_void;
        let length = buffer.len() as u32;
        self.read_buffer = Some(buffer);
        let Some(context) = self.context.as_ref() else {
            return;
        };
        context
            .read_capacity
            .store(length as usize, Ordering::Release);
        let Some(_frame) = context.lifecycle.admit_api() else {
            context.read_capacity.store(0, Ordering::Release);
            self.read_buffer = None;
            return;
        };
        let result = unsafe { WinHttpReadData(self.request, pointer, length, ptr::null_mut()) };
        drop(_frame);
        if let Err(error) = result {
            if !is_pending(&error) {
                self.close_with_error(TransportError::WinHttp(
                    "WinHttpReadData",
                    error_code(&error),
                ));
            }
        }
    }

    fn read_complete(&mut self, bytes: Vec<u8>) {
        let capacity = self.read_buffer.as_ref().map(Vec::len).unwrap_or(0);
        let action = if bytes.len() > capacity {
            PendingRead::TooLarge
        } else {
            after_read(
                self.response_body.len(),
                bytes.len(),
                self.content_length,
                self.response_limit,
            )
        };
        if action != PendingRead::TooLarge {
            self.response_body.extend_from_slice(&bytes);
        }
        self.pending_read = Some(action);
    }

    fn query_u32(&self, query: u32) -> Result<u32, TransportError> {
        let mut value = 0u32;
        let mut size = std::mem::size_of::<u32>() as u32;
        let mut index = 0u32;
        unsafe {
            WinHttpQueryHeaders(
                self.request,
                query | WINHTTP_QUERY_FLAG_NUMBER,
                PCWSTR::null(),
                Some((&mut value as *mut u32).cast()),
                &mut size,
                &mut index,
            )
        }
        .map_err(|error| TransportError::WinHttp("WinHttpQueryHeaders", error_code(&error)))?;
        Ok(value)
    }

    fn check_header_cap(&self) -> Result<(), TransportError> {
        let mut buffer = vec![0u8; MAX_RESPONSE_HEADER_BYTES];
        let mut size = buffer.len() as u32;
        let mut index = 0u32;
        let result = unsafe {
            WinHttpQueryHeaders(
                self.request,
                WINHTTP_QUERY_RAW_HEADERS_CRLF,
                PCWSTR::null(),
                Some(buffer.as_mut_ptr().cast()),
                &mut size,
                &mut index,
            )
        };
        match result {
            Ok(()) => Ok(()),
            Err(error) if error_code(&error) == 122 || error_code(&error) == 0x8007_007A => {
                Err(TransportError::ResponseHeadersTooLarge)
            }
            Err(error) => Err(TransportError::WinHttp(
                "WinHttpQueryHeaders",
                error_code(&error),
            )),
        }
    }

    fn cancel(&mut self) {
        self.cancelled = true;
        self.close_request();
    }

    fn close_with_error(&mut self, error: TransportError) {
        if self.close_error.is_none() {
            self.close_error = Some(error);
        }
        self.close_request();
    }

    fn close_request(&mut self) {
        let Some(context) = self.context.as_ref() else {
            return;
        };
        if !context.lifecycle.begin_close() {
            return;
        }
        let Some(_frame) = context.lifecycle.admit_close_api() else {
            return;
        };
        let result = unsafe { WinHttpCloseHandle(self.request) };
        drop(_frame);
        if let Err(error) = result {
            if self.close_error.is_none() {
                self.close_error = Some(TransportError::WinHttp(
                    "WinHttpCloseHandle",
                    error_code(&error),
                ));
            }
        }
    }

    fn maybe_finish(&mut self) -> bool {
        if !self.context_is_reclaimable() {
            return false;
        }
        let token = self.registration_token.take().expect("callback token");
        if !CallbackRegistry::remove_if_reclaimable(token) {
            self.registration_token = Some(token);
            return false;
        }
        self.context = None;
        self.request = ptr::null_mut();
        self.close_parents();
        self.send_result();
        true
    }

    fn context_is_reclaimable(&self) -> bool {
        let Some(context) = self.context.as_ref() else {
            return false;
        };
        let Some(token) = self.registration_token else {
            return false;
        };
        context.lifecycle.can_reclaim() && CallbackRegistry::can_reclaim(token)
    }

    fn send_result(&mut self) {
        if self.result_sent {
            return;
        }
        self.result_sent = true;
        let result = if self.cancelled {
            Err(TransportError::Cancelled)
        } else if let Some(error) = self.close_error.clone() {
            Err(error)
        } else {
            match self.status_code {
                Some(status_code) => Ok(HttpResponse {
                    status_code,
                    body: std::mem::take(&mut self.response_body),
                }),
                None => Err(TransportError::CallbackClosed),
            }
        };
        let _ = self.result_tx.send(result);
    }

    fn close_handles(&mut self) {
        if !self.request.is_null() {
            unsafe {
                let _ = WinHttpCloseHandle(self.request);
            }
            self.request = ptr::null_mut();
        }
        self.close_parents();
    }

    fn close_parents(&mut self) {
        if !self.connect.is_null() {
            unsafe {
                let _ = WinHttpCloseHandle(self.connect);
            }
            self.connect = ptr::null_mut();
        }
        if !self.session.is_null() {
            unsafe {
                let _ = WinHttpCloseHandle(self.session);
            }
            self.session = ptr::null_mut();
        }
    }
}

impl Drop for Owner {
    fn drop(&mut self) {
        if let Some(token) = self.registration_token.take() {
            CallbackRegistry::unregister(token);
        }
        self.context = None;
        self.close_handles();
    }
}

impl Drop for CallbackFrame {
    fn drop(&mut self) {
        if let Ok(mut state) = self.entry.state.lock() {
            state.callback_frames = state.callback_frames.saturating_sub(1);
        }
        let _ = self
            .context
            .events
            .send(OwnerMessage::Event(Event::FrameReleased(self.resource)));
    }
}

unsafe extern "system" fn status_callback(
    _request: *mut c_void,
    context_value: usize,
    status: u32,
    information: *mut c_void,
    information_length: u32,
) {
    let Some(frame) = CallbackRegistry::admit(context_value) else {
        return;
    };
    let context = frame.context.clone();
    let frame = if status == WINHTTP_CALLBACK_STATUS_READ_COMPLETE {
        frame.with_resource(FrameResource::ReadBuffer)
    } else {
        frame
    };
    match status {
        WINHTTP_CALLBACK_STATUS_SENDREQUEST_COMPLETE => {
            let _ = context
                .events
                .send(OwnerMessage::Event(Event::SendComplete));
        }
        WINHTTP_CALLBACK_STATUS_HEADERS_AVAILABLE => {
            let _ = context
                .events
                .send(OwnerMessage::Event(Event::HeadersAvailable));
        }
        WINHTTP_CALLBACK_STATUS_READ_COMPLETE => {
            let capacity = context.read_capacity.load(Ordering::Acquire);
            let length = information_length as usize;
            if information.is_null() || length > capacity {
                let _ = context
                    .events
                    .send(OwnerMessage::Event(Event::ReadCompleteInvalid));
            } else {
                let bytes = if length == 0 {
                    Vec::new()
                } else {
                    unsafe { std::slice::from_raw_parts(information.cast::<u8>(), length).to_vec() }
                };
                let _ = context
                    .events
                    .send(OwnerMessage::Event(Event::ReadComplete(bytes)));
            }
        }
        WINHTTP_CALLBACK_STATUS_REQUEST_ERROR => {
            let code = if information.is_null() {
                0
            } else {
                unsafe {
                    (*(information
                        .cast::<windows::Win32::Networking::WinHttp::WINHTTP_ASYNC_RESULT>()))
                    .dwError
                }
            };
            let _ = context
                .events
                .send(OwnerMessage::Event(Event::RequestError(code)));
        }
        WINHTTP_CALLBACK_STATUS_HANDLE_CLOSING => {
            context.lifecycle.observe_terminal();
            CallbackRegistry::mark_terminal(context_value);
            if !context.terminal_sent.swap(true, Ordering::SeqCst) {
                let _ = context
                    .events
                    .send(OwnerMessage::Event(Event::HandleClosing));
            }
        }
        _ => {}
    }
    drop(frame);
}

fn wide(value: &str) -> Vec<u16> {
    value.encode_utf16().chain(std::iter::once(0)).collect()
}

fn is_pending(error: &windows::core::Error) -> bool {
    let code = error_code(error);
    code == 997 || code == 0x8007_03E5
}

fn error_code(error: &windows::core::Error) -> u32 {
    error.code().0 as u32
}

fn last_error_code() -> u32 {
    std::io::Error::last_os_error().raw_os_error().unwrap_or(0) as u32
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::time::Duration;

    static BEFORE_SEND: Mutex<Option<(u16, Sender<()>, Receiver<()>)>> = Mutex::new(None);

    pub(super) fn pause_before_send(port: u16) {
        let mut gate = BEFORE_SEND.lock().unwrap();
        if gate.as_ref().is_some_and(|entry| entry.0 == port) {
            let (_, ready, resume) = gate.take().unwrap();
            drop(gate);
            ready.send(()).unwrap();
            resume.recv_timeout(Duration::from_secs(5)).unwrap();
        }
    }

    #[test]
    fn cancellation_before_send_never_connects() {
        for use_handle in [true, false] {
            let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
            listener.set_nonblocking(true).unwrap();
            let port = listener.local_addr().unwrap().port();
            let (ready, started) = mpsc::channel();
            let (resume, blocked) = mpsc::channel();
            *BEFORE_SEND.lock().unwrap() = Some((port, ready, blocked));
            let request = start_post(&format!("http://127.0.0.1:{port}/blocked"), b"{}").unwrap();
            let handle = request.cancellation_handle();
            started.recv_timeout(Duration::from_secs(5)).unwrap();
            if use_handle {
                handle.cancel().unwrap();
            } else {
                request.cancel().unwrap();
            }
            resume.send(()).unwrap();
            assert_eq!(request.wait(), Err(TransportError::Cancelled));
            handle.wait_for_completion().unwrap();
            assert_eq!(listener.accept().unwrap_err().kind(), std::io::ErrorKind::WouldBlock);
        }
    }

    fn loopback_server(
        response: &[u8],
        hold_open: Option<Sender<()>>,
    ) -> (u16, std::thread::JoinHandle<Vec<u8>>) {
        let listener = TcpListener::bind(("127.0.0.1", 0)).expect("bind loopback");
        let port = listener.local_addr().expect("local address").port();
        let response = response.to_vec();
        let join = std::thread::spawn(move || {
            let (mut stream, _) = listener.accept().expect("accept loopback");
            stream
                .set_read_timeout(Some(Duration::from_secs(3)))
                .expect("set read timeout");
            let mut request = Vec::new();
            let mut buffer = [0u8; 4096];
            loop {
                match stream.read(&mut buffer) {
                    Ok(0) => break,
                    Ok(size) => {
                        request.extend_from_slice(&buffer[..size]);
                        if request.windows(4).any(|window| window == b"\r\n\r\n") {
                            break;
                        }
                    }
                    Err(_) => break,
                }
            }
            let header_end = request
                .windows(4)
                .position(|window| window == b"\r\n\r\n")
                .map(|index| index + 4);
            if let Some(header_end) = header_end {
                let headers = String::from_utf8_lossy(&request[..header_end]);
                let content_length = headers
                    .lines()
                    .find_map(|line| line.strip_prefix("Content-Length: "))
                    .and_then(|value| value.trim().parse::<usize>().ok())
                    .unwrap_or(0);
                while request.len() - header_end < content_length {
                    match stream.read(&mut buffer) {
                        Ok(0) | Err(_) => break,
                        Ok(size) => request.extend_from_slice(&buffer[..size]),
                    }
                }
            }
            stream.write_all(&response).expect("write response");
            if let Some(sent) = hold_open {
                sent.send(()).unwrap();
                let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
                let mut byte = [0u8; 1];
                let _ = stream.read(&mut byte);
            }
            request
        });
        (port, join)
    }

    #[test]
    fn loopback_post_returns_body_and_preserves_request_body() {
        let (port, server) = loopback_server(
            b"HTTP/1.1 200 OK\r\nContent-Length: 8\r\nConnection: close\r\n\r\naccepted",
            None,
        );
        let request = start_post(&format!("http://127.0.0.1:{port}/success"), br#"{"x":1}"#)
            .expect("start request");
        let response = request.wait().expect("response");
        assert_eq!(response.status_code, 200);
        assert_eq!(response.body, b"accepted");
        let request_bytes = server.join().expect("server thread");
        assert!(String::from_utf8_lossy(&request_bytes).contains("{\"x\":1}"));
    }

    #[test]
    fn cloud_endpoint_redirect_never_forwards_post() {
        let redirected = TcpListener::bind(("127.0.0.1", 0)).unwrap();
        redirected.set_nonblocking(true).unwrap();
        let destination = redirected.local_addr().unwrap();
        let redirect = format!(
            "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://{destination}/next\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        );
        let (port, server) = loopback_server(redirect.as_bytes(), None);
        let response = start_cloud_post(
            &format!("http://127.0.0.1:{port}/team?version=1"),
            b"{}",
            "synthetic",
        )
        .unwrap()
        .wait()
        .unwrap();
        assert_eq!(response.status_code, 307);
        assert!(server
            .join()
            .unwrap()
            .starts_with(b"POST /team/chat/completions?version=1 "));
        let redirected_posts = redirected.incoming().take_while(Result::is_ok).count();
        assert_eq!(redirected_posts, 0);
    }

    #[test]
    fn loopback_redirect_is_returned_without_following() {
        let (port, server) = loopback_server(
            b"HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1/secret\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            None,
        );
        let response = start_post(&format!("http://127.0.0.1:{port}/redirect"), b"{}")
            .expect("start")
            .wait()
            .expect("response");
        assert_eq!(response.status_code, 302);
        assert!(response.body.is_empty());
        let _ = server.join().expect("server thread");
    }

    #[test]
    fn loopback_unknown_length_body_obeys_chat_and_model_limits() {
        for models in [false, true] {
            let limit = crate::cloud_check::response_limit(models);
            for chunked in [false, true] {
                for (length, json) in [(limit, false), (limit + 1, false), (limit + 1, true)] {
                    let mut body = if json && models {
                        br#"{"data":[{"id":"ok"}]}"#.to_vec()
                    } else if json {
                        br#"{"choices":[{"message":{"content":"ok"}}]}"#.to_vec()
                    } else {
                        Vec::new()
                    };
                    body.resize(length, if json { b' ' } else { b'x' });
                    let mut response = b"HTTP/1.1 200 OK\r\nConnection: close\r\n".to_vec();
                    if chunked {
                        response.extend_from_slice(b"Transfer-Encoding: chunked\r\n\r\n");
                        response.extend_from_slice(format!("{length:x}\r\n").as_bytes());
                    } else {
                        response.extend_from_slice(b"\r\n");
                    }
                    response.extend_from_slice(&body);
                    if chunked {
                        response.extend_from_slice(b"\r\n0\r\n\r\n");
                    }
                    let (port, server) = loopback_server(&response, None);
                    let address = format!("http://127.0.0.1:{port}/body");
                    let result = start_owned_request(
                        if models { "GET" } else { "POST" },
                        LocalEndpoint::parse(&address).unwrap(),
                        &[],
                        request_headers(None).unwrap(),
                        limit,
                    )
                    .unwrap()
                    .wait();
                    server.join().unwrap();
                    if length == limit {
                        assert_eq!(result.unwrap().body, body);
                    } else {
                        assert_eq!(result.unwrap_err(), TransportError::ResponseBodyTooLarge);
                    }
                }
            }
        }
    }

    #[test]
    fn loopback_response_body_cap_is_enforced_before_reading_body() {
        let (port, server) = loopback_server(
            b"HTTP/1.1 200 OK\r\nContent-Length: 65537\r\nConnection: close\r\n\r\n",
            None,
        );
        let result = start_post(&format!("http://127.0.0.1:{port}/large"), b"{}")
            .expect("start")
            .wait();
        assert_eq!(result, Err(TransportError::ResponseBodyTooLarge));
        let _ = server.join().expect("server thread");
    }

    #[test]
    fn loopback_response_header_cap_is_enforced_before_status_use() {
        let mut response = b"HTTP/1.1 200 OK\r\nX-Fill: ".to_vec();
        response.extend(std::iter::repeat_n(b'X', MAX_RESPONSE_HEADER_BYTES));
        response.extend_from_slice(b"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        let response: &'static [u8] = Box::leak(response.into_boxed_slice());
        let (port, server) = loopback_server(response, None);
        let result = start_post(&format!("http://127.0.0.1:{port}/large-header"), b"{}")
            .expect("start")
            .wait();
        assert_eq!(result, Err(TransportError::ResponseHeadersTooLarge));
        let _ = server.join().expect("server thread");
    }
    #[test]
    fn cancellation_completes_while_read_is_pending() {
        let (sent, received) = mpsc::channel();
        let (port, server) = loopback_server(
            b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 1024\r\nConnection: keep-alive\r\n\r\n",
            Some(sent),
        );
        let request =
            start_post(&format!("http://127.0.0.1:{port}/blocked"), b"{}").expect("start");
        let cancellation = request.cancellation_handle();
        received.recv_timeout(Duration::from_secs(5)).unwrap();
        let cancel_result = cancellation.cancel_and_wait();
        assert!(cancel_result.is_ok(), "owner completion: {cancel_result:?}");
        let result = request.wait();
        assert_eq!(result, Err(TransportError::Cancelled));
        let _ = server.join().expect("server thread");
    }

    #[test]
    fn cancellation_signal_returns_after_receiver_drop_before_completion_publication() {
        let (command_tx, command_rx) = mpsc::channel();
        drop(command_rx);
        let owner_done = Arc::new(OwnerCompletion::new());
        let cancellation = AsyncCancellation {
            command_tx,
            owner_done: owner_done.clone(),
        };
        let (returned_tx, returned_rx) = mpsc::channel();
        let cancel_thread = thread::spawn(move || {
            let result = cancellation.cancel();
            returned_tx
                .send(result)
                .expect("report cancellation result");
        });

        let result = match returned_rx.recv_timeout(Duration::from_secs(1)) {
            Ok(result) => {
                owner_done.publish(Ok(()));
                cancel_thread.join().expect("join cancellation thread");
                result
            }
            Err(error) => {
                owner_done.publish(Err(TransportError::OwnerDisconnected));
                let _ = cancel_thread.join();
                panic!("cancellation did not return before completion publication: {error}");
            }
        };

        assert_eq!(result, Ok(()));
        assert_eq!(owner_done.wait(), Ok(()));
    }

    #[test]
    fn cancellation_completion_is_repeatable_across_clones_after_owner_exit() {
        let (port, server) = loopback_server(
            b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            None,
        );
        let request =
            start_post(&format!("http://127.0.0.1:{port}/complete"), b"{}").expect("start");
        let first = request.cancellation_handle();
        let second = first.clone();
        assert_eq!(request.wait().unwrap().status_code, 200);
        let first_thread = thread::spawn(move || first.cancel_and_wait());
        let second_thread = thread::spawn(move || second.cancel_and_wait());
        assert!(first_thread.join().unwrap().is_ok());
        assert!(second_thread.join().unwrap().is_ok());
        let _ = server.join().expect("server thread");
    }
    #[test]
    fn endpoint_rejects_dns_and_redirectable_schemes() {
        assert_eq!(
            LocalEndpoint::parse("https://127.0.0.1:80/x"),
            Err(EndpointError::InvalidScheme)
        );
        assert_eq!(
            LocalEndpoint::parse("http://localhost:80/x"),
            Err(EndpointError::DnsNameNotAllowed)
        );
        assert!(LocalEndpoint::parse("http://127.0.0.1:4321/chat").is_ok());
        assert!(LocalEndpoint::parse("http://[::1]:4321/chat").is_ok());
    }

    #[test]
    fn local_equivalent_ipv6_loopback_literals_are_canonical_and_match_configuration() {
        for host in ["[::1]", "[0:0:0:0:0:0:0:1]", "[0:0::0001]"] {
            let endpoint = format!("http://{host}:4321/v1/chat/completions");
            assert!(crate::ai::validate_local_endpoint(&endpoint).is_ok());
            let parsed = LocalEndpoint::parse(&endpoint).expect("explicit IPv6 loopback");
            assert_eq!(parsed.host, "::1");
            assert_eq!(parsed.origin(), "http://[::1]:4321");
        }
        for host in [
            "[::2]",
            "[0:0:0:0:0:0:0:2]",
            "[2001:db8::1]",
            "[::ffff:127.0.0.1]",
            "[::ffff:192.0.2.1]",
            "127.0.0.2",
            "192.168.1.1",
            "localhost",
            "[::gg]",
            "[0:0:0:0:0:0:0:0:1]",
        ] {
            let endpoint = format!("http://{host}:4321/v1/chat/completions");
            assert!(crate::ai::validate_local_endpoint(&endpoint).is_err());
            assert!(LocalEndpoint::parse(&endpoint).is_err());
        }
    }

    #[test]
    fn cloud_request_paths_expand_base_urls_without_rewriting_complete_endpoints() {
        for (url, path) in [
            ("https://api.deepseek.com", "/v1/chat/completions"),
            ("https://api.deepseek.com/", "/v1/chat/completions"),
            ("https://api.deepseek.com/v1/", "/v1/chat/completions"),
            ("https://api.example.com/api/v1", "/api/v1/chat/completions"),
            (
                "https://api.deepseek.com/v1/chat/completions",
                "/v1/chat/completions",
            ),
            (
                "https://api.example.com/custom/chat/completions",
                "/custom/chat/completions",
            ),
        ] {
            assert_eq!(LocalEndpoint::parse_cloud(url).unwrap().path, path, "{url}");
        }
    }

    #[test]
    fn cloud_endpoint_and_owned_authorization_are_bounded_and_redacted() {
        let endpoint =
            LocalEndpoint::parse_cloud("https://API.Example:443/v1/chat/completions").unwrap();
        assert!(endpoint.secure);
        assert_eq!(endpoint.origin(), "https://api.example");
        assert_eq!(
            LocalEndpoint::parse_cloud("https://[2001:0DB8::0001]:443/x")
                .unwrap()
                .origin(),
            "https://[2001:db8::1]"
        );
        assert_eq!(
            LocalEndpoint::parse_cloud("https://[::1]:9443/x")
                .unwrap()
                .origin(),
            "https://[::1]:9443"
        );
        for value in [
            "http://api.example/x",
            "https://user@api.example",
            "https://api.example?token=secret",
            "https://api.example/x#y",
            "https://api.example:65536/x",
            "https://[::gg]/x",
            "https://api.example/x\r\nInjected: x",
        ] {
            assert!(LocalEndpoint::parse_cloud(value).is_err());
        }
        let key = "synthetic-header-canary";
        let headers = request_headers(Some(key)).unwrap();
        assert!(String::from_utf16_lossy(&headers)
            .contains(&format!("Authorization: Bearer {key}\r\n")));
        assert!(
            !String::from_utf16_lossy(&request_headers(None).unwrap()).contains("Authorization")
        );
        for bad in [
            "",
            "canary\r\nInjected: value",
            "canary\0key",
            "with space",
            "\u{00e9}",
        ] {
            let error = request_headers(Some(bad)).unwrap_err();
            assert_eq!(error, TransportError::InvalidAuthorization);
            assert!(!format!("{error:?}").contains("canary"));
        }
        assert!(request_headers(Some(&"x".repeat(4097))).is_err());
    }

    #[test]
    fn https_to_plain_loopback_refuses_downgrade() {
        use std::io::{Read, Write};
        use std::net::TcpListener;
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        listener.set_nonblocking(true).unwrap();
        let endpoint = format!(
            "https://{}/v1/chat/completions",
            listener.local_addr().unwrap()
        );
        let fixture = thread::spawn(move || {
            let until = std::time::Instant::now() + std::time::Duration::from_secs(5);
            loop {
                match listener.accept() {
                    Ok((mut stream, _)) => {
                        stream
                            .set_read_timeout(Some(std::time::Duration::from_secs(3)))
                            .unwrap();
                        let mut hello = [0; 2048];
                        let read = stream.read(&mut hello).unwrap_or(0);
                        // The key and HTTP body cannot precede certificate verification.
                        let bytes = &hello[..read];
                        assert!(!bytes.windows(6).any(|part| part == b"Bearer"));
                        assert!(!bytes.windows(7).any(|part| part == b"private"));
                        let _ = stream.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}");
                        return;
                    }
                    Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => {
                        if std::time::Instant::now() >= until {
                            return;
                        }
                        thread::sleep(std::time::Duration::from_millis(5));
                    }
                    Err(_) => return,
                }
            }
        });
        assert!(
            start_cloud_post(&endpoint, b"private", "synthetic-tls-canary")
                .unwrap()
                .wait()
                .is_err()
        );
        fixture.join().unwrap();
    }

    fn callback_context() -> (Arc<CallbackContext>, Receiver<OwnerMessage>) {
        let (events, received) = mpsc::channel();
        (
            Arc::new(CallbackContext {
                events,
                lifecycle: Lifecycle::new(),
                terminal_sent: AtomicBool::new(false),
                read_capacity: AtomicUsize::new(0),
            }),
            received,
        )
    }

    fn owner_fixture(
        context: Arc<CallbackContext>,
        token: usize,
        events: Receiver<OwnerMessage>,
    ) -> Owner {
        Owner {
            endpoint: LocalEndpoint::parse("http://127.0.0.1:1/test").unwrap(),
            request_body: b"owned request".to_vec(),
            request_headers: request_headers(None).unwrap(),
            events,
            result_tx: mpsc::channel().0,
            session: ptr::null_mut(),
            connect: ptr::null_mut(),
            request: ptr::null_mut(),
            context: Some(context),
            registration_token: Some(token),
            status_code: None,
            content_length: None,
            response_limit: MAX_RESPONSE_BODY_BYTES,
            response_body: Vec::new(),
            read_buffer: Some(vec![0; 8]),
            pending_read: None,
            close_error: None,
            cancelled: false,
            result_sent: false,
        }
    }

    #[test]
    fn registry_retirement_waits_for_admission_and_rejects_late_callback_without_context() {
        let (context, received) = callback_context();
        let weak = Arc::downgrade(&context);
        let token = CallbackRegistry::register(context.clone()).unwrap();
        let mut owner = owner_fixture(context.clone(), token, received);
        let api = context.lifecycle.admit_api().unwrap();
        let (admitted_tx, admitted_rx) = mpsc::channel();
        let (release_tx, release_rx) = mpsc::channel();
        let worker = thread::spawn(move || {
            let frame = CallbackRegistry::admit(token).unwrap();
            admitted_tx.send(()).unwrap();
            release_rx.recv().unwrap();
            drop(frame);
        });
        admitted_rx.recv().unwrap();
        assert!(!context.lifecycle.begin_close());
        unsafe {
            status_callback(
                ptr::null_mut(),
                token,
                WINHTTP_CALLBACK_STATUS_HANDLE_CLOSING,
                ptr::null_mut(),
                0,
            )
        };
        assert!(!owner.maybe_finish());
        assert!(CallbackRegistry::admit(token).is_none());
        assert!(owner.read_buffer.is_some());
        assert_eq!(owner.request_body, b"owned request");
        drop(api);
        assert!(context.lifecycle.begin_close());
        let close_api = context.lifecycle.admit_close_api().unwrap();
        release_tx.send(()).unwrap();
        worker.join().unwrap();
        assert!(!owner.maybe_finish());
        drop(close_api);
        drop(context);
        assert!(owner.maybe_finish());
        assert!(weak.upgrade().is_none());
        // A nonzero invalid pointer must never be examined after retirement.
        unsafe {
            status_callback(
                ptr::null_mut(),
                token,
                WINHTTP_CALLBACK_STATUS_READ_COMPLETE,
                1usize as *mut c_void,
                u32::MAX,
            )
        };
        let (replacement, _) = callback_context();
        let replacement_token = CallbackRegistry::register(replacement).unwrap();
        assert_ne!(replacement_token, token);
        assert!(CallbackRegistry::admit(token).is_none());
        CallbackRegistry::unregister(replacement_token);
    }

    #[test]
    fn registry_retirement_before_admission_rejects_duplicate_terminal_notifications() {
        let (context, received) = callback_context();
        let token = CallbackRegistry::register(context.clone()).unwrap();
        let owner = owner_fixture(context.clone(), token, received);
        assert!(context.lifecycle.begin_close());
        unsafe {
            status_callback(
                ptr::null_mut(),
                token,
                WINHTTP_CALLBACK_STATUS_HANDLE_CLOSING,
                ptr::null_mut(),
                0,
            );
            status_callback(
                ptr::null_mut(),
                token,
                WINHTTP_CALLBACK_STATUS_HANDLE_CLOSING,
                ptr::null_mut(),
                0,
            );
        }
        assert!(CallbackRegistry::admit(token).is_none());
        assert!(context.lifecycle.admit_api().is_none());
        assert!(owner.context_is_reclaimable());
        let messages: Vec<_> = owner.events.try_iter().collect();
        assert_eq!(
            messages
                .iter()
                .filter(|message| matches!(message, OwnerMessage::Event(Event::HandleClosing)))
                .count(),
            1
        );
    }

    #[test]
    fn callback_registration_failure_releases_context_and_closes_handles_before_send() {
        let (context, received) = callback_context();
        let weak = Arc::downgrade(&context);
        let token = CallbackRegistry::register(context.clone()).unwrap();
        let mut owner = owner_fixture(context, token, received);
        let agent = wide("LingxiTransportTest");
        let host = wide("127.0.0.1");
        let method = wide("POST");
        let path = wide("/failure");
        unsafe {
            owner.session = WinHttpOpen(
                PCWSTR(agent.as_ptr()),
                WINHTTP_ACCESS_TYPE_NO_PROXY,
                PCWSTR::null(),
                PCWSTR::null(),
                WINHTTP_FLAG_ASYNC,
            );
            assert!(!owner.session.is_null());
            owner.connect = WinHttpConnect(owner.session, PCWSTR(host.as_ptr()), 1, 0);
            assert!(!owner.connect.is_null());
            owner.request = WinHttpOpenRequest(
                owner.connect,
                PCWSTR(method.as_ptr()),
                PCWSTR(path.as_ptr()),
                PCWSTR::null(),
                PCWSTR::null(),
                ptr::null(),
                WINHTTP_OPEN_REQUEST_FLAGS(0),
            );
            assert!(!owner.request.is_null());
        }
        let failure = unsafe {
            WinHttpSetStatusCallback(
                ptr::null_mut(),
                Some(status_callback),
                WINHTTP_CALLBACK_FLAG_ALL_NOTIFICATIONS,
                0,
            )
        };
        assert_eq!(failure.map(|callback| callback as usize), Some(usize::MAX));
        assert!(matches!(
            owner.finish_callback_registration(failure),
            Err(TransportError::Setup("WinHttpSetStatusCallback", _))
        ));
        assert!(owner.session.is_null() && owner.connect.is_null() && owner.request.is_null());
        assert!(owner.context.is_none() && owner.registration_token.is_none());
        assert!(weak.upgrade().is_none());
        assert!(CallbackRegistry::admit(token).is_none());
    }

    #[test]
    fn registry_token_exhaustion_fails_closed_without_wraparound() {
        const CHILD: &str = "LINGXI_TEST_CALLBACK_TOKEN_EXHAUSTION";
        if std::env::var_os(CHILD).is_some() {
            NEXT_CALLBACK_TOKEN.store(usize::MAX, Ordering::Relaxed);
            for _ in 0..2 {
                let (context, _) = callback_context();
                assert!(matches!(
                    CallbackRegistry::register(context),
                    Err(TransportError::Setup("callback token exhausted", _))
                ));
            }
            assert_eq!(NEXT_CALLBACK_TOKEN.load(Ordering::Relaxed), usize::MAX);
            return;
        }
        let output = std::process::Command::new(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "transport::tests::registry_token_exhaustion_fails_closed_without_wraparound",
                "--nocapture",
            ])
            .env(CHILD, "1")
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "{}
{}",
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr)
        );
    }

    #[test]
    fn read_complete_rejects_null_and_oversize_metadata_before_copy() {
        let (context, received) = callback_context();
        let token = CallbackRegistry::register(context.clone()).unwrap();
        context.read_capacity.store(8, Ordering::Release);
        for (pointer, length) in [
            (ptr::null_mut(), 0),
            (ptr::null_mut(), 1),
            (1usize as *mut c_void, 9),
        ] {
            unsafe {
                status_callback(
                    ptr::null_mut(),
                    token,
                    WINHTTP_CALLBACK_STATUS_READ_COMPLETE,
                    pointer,
                    length,
                )
            };
            assert!(matches!(
                received.recv().unwrap(),
                OwnerMessage::Event(Event::ReadCompleteInvalid)
            ));
            assert!(matches!(
                received.recv().unwrap(),
                OwnerMessage::Event(Event::FrameReleased(FrameResource::ReadBuffer))
            ));
        }
        CallbackRegistry::unregister(token);
    }

    #[test]
    fn failed_read_retains_buffer_until_terminal_and_admitted_callback_release() {
        let (context, received) = callback_context();
        let token = CallbackRegistry::register(context.clone()).unwrap();
        let mut owner = owner_fixture(context, token, received);
        let callback = CallbackRegistry::admit(token).unwrap();
        // The fixture has no native request, forcing the real ReadData error path.
        owner.issue_read();
        assert!(matches!(
            owner.close_error,
            Some(TransportError::WinHttp("WinHttpReadData", _))
        ));
        assert!(owner.read_buffer.is_some());
        unsafe {
            status_callback(
                ptr::null_mut(),
                token,
                WINHTTP_CALLBACK_STATUS_HANDLE_CLOSING,
                ptr::null_mut(),
                0,
            )
        };
        assert!(!owner.maybe_finish());
        drop(callback);
        assert!(owner.maybe_finish());
    }

    #[test]
    fn read_buffer_is_retained_until_real_callback_frame_release() {
        let (context, received) = callback_context();
        let token = CallbackRegistry::register(context.clone()).unwrap();
        let mut owner = owner_fixture(context.clone(), token, received);
        let mut bytes = *b"response";
        context.read_capacity.store(8, Ordering::Release);
        let api = context.lifecycle.admit_api().unwrap();
        unsafe {
            status_callback(
                ptr::null_mut(),
                token,
                WINHTTP_CALLBACK_STATUS_READ_COMPLETE,
                bytes.as_mut_ptr().cast(),
                8,
            )
        };
        let complete = owner.events.recv().unwrap();
        owner.handle_message(complete);
        assert_eq!(owner.response_body, b"response");
        assert!(owner.read_buffer.is_some());
        assert!(!context.lifecycle.begin_close());
        drop(api);
        owner.pending_read = None;
        let release = owner.events.recv().unwrap();
        owner.handle_message(release);
        assert!(owner.read_buffer.is_none());
        assert_eq!(context.read_capacity.load(Ordering::Acquire), 0);
    }
}

#[cfg(test)]
#[path = "../tests/support/cloud_tls.rs"]
mod cloud_tls_tests;
