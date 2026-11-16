#![cfg(windows)]

use std::ffi::c_void;
use std::ptr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver, Sender};
use std::sync::Mutex;
use std::thread::{self, JoinHandle};

use windows::core::PCWSTR;
use windows::Win32::Networking::WinHttp::{
    WinHttpCloseHandle, WinHttpConnect, WinHttpOpen, WinHttpOpenRequest, WinHttpQueryHeaders,
    WinHttpReadData, WinHttpReceiveResponse, WinHttpSendRequest, WinHttpSetOption,
    WinHttpSetStatusCallback, WinHttpSetTimeouts, WINHTTP_ACCESS_TYPE_NO_PROXY,
    WINHTTP_CALLBACK_FLAG_ALL_NOTIFICATIONS, WINHTTP_CALLBACK_STATUS_HANDLE_CLOSING,
    WINHTTP_CALLBACK_STATUS_HEADERS_AVAILABLE, WINHTTP_CALLBACK_STATUS_READ_COMPLETE,
    WINHTTP_CALLBACK_STATUS_REQUEST_ERROR, WINHTTP_CALLBACK_STATUS_SENDREQUEST_COMPLETE,
    WINHTTP_FLAG_ASYNC, WINHTTP_OPEN_REQUEST_FLAGS, WINHTTP_OPTION_CONTEXT_VALUE,
    WINHTTP_OPTION_REDIRECT_POLICY, WINHTTP_OPTION_REDIRECT_POLICY_NEVER,
    WINHTTP_QUERY_CONTENT_LENGTH, WINHTTP_QUERY_FLAG_NUMBER, WINHTTP_QUERY_RAW_HEADERS_CRLF,
    WINHTTP_QUERY_STATUS_CODE,
};

pub const MAX_REQUEST_BODY_BYTES: usize = 16 * 1024;
pub const MAX_RESPONSE_BODY_BYTES: usize = 64 * 1024;
pub const MAX_RESPONSE_HEADER_BYTES: usize = 16 * 1024;
pub const MAX_ENDPOINT_BYTES: usize = 2 * 1024;
const REQUEST_TIMEOUT_MS: i32 = 10_000;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LocalEndpoint {
    host: String,
    port: u16,
    path: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EndpointError {
    TooLong,
    InvalidScheme,
    InvalidAuthority,
    DnsNameNotAllowed,
    InvalidPort,
    EmptyPath,
}

impl LocalEndpoint {
    pub fn parse(value: &str) -> Result<Self, EndpointError> {
        if value.len() > MAX_ENDPOINT_BYTES {
            return Err(EndpointError::TooLong);
        }
        let rest = value
            .strip_prefix("http://")
            .ok_or(EndpointError::InvalidScheme)?;
        let (authority, path) = rest.split_once('/').ok_or(EndpointError::EmptyPath)?;
        if path.is_empty() || path.contains('#') {
            return Err(EndpointError::EmptyPath);
        }
        let (host, port) = match authority.split_once(':') {
            Some((host, port)) => {
                if host != "127.0.0.1" {
                    return Err(EndpointError::DnsNameNotAllowed);
                }
                if port.is_empty() {
                    return Err(EndpointError::InvalidAuthority);
                }
                (
                    host,
                    port.parse::<u16>()
                        .map_err(|_| EndpointError::InvalidPort)?,
                )
            }
            None if authority == "127.0.0.1" => (authority, 80),
            None => return Err(EndpointError::DnsNameNotAllowed),
        };
        if port == 0 || authority.contains('@') || authority.contains('?') {
            return Err(EndpointError::InvalidAuthority);
        }
        Ok(Self {
            host: host.to_owned(),
            port,
            path: format!("/{path}"),
        })
    }

    pub fn port(&self) -> u16 {
        self.port
    }
}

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
    Setup(&'static str, u32),
    WinHttp(&'static str, u32),
    CallbackClosed,
    OwnerDisconnected,
}

impl From<EndpointError> for TransportError {
    fn from(error: EndpointError) -> Self {
        Self::Endpoint(error)
    }
}

pub struct AsyncRequest {
    command_tx: Sender<OwnerMessage>,
    result_rx: Receiver<Result<HttpResponse, TransportError>>,
    join: Option<JoinHandle<()>>,
}

impl AsyncRequest {
    pub fn cancel(&self) -> Result<(), TransportError> {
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
        let _ = self.command_tx.send(OwnerMessage::Cancel);
    }
}

pub fn start_post(endpoint: &str, body: &[u8]) -> Result<AsyncRequest, TransportError> {
    let endpoint = LocalEndpoint::parse(endpoint)?;
    if body.len() > MAX_REQUEST_BODY_BYTES {
        return Err(TransportError::RequestBodyTooLarge);
    }
    let body = body.to_vec();
    let (command_tx, command_rx) = mpsc::channel();
    let (result_tx, result_rx) = mpsc::channel();
    let owner_message_tx = command_tx.clone();
    let join = thread::Builder::new()
        .name("lingxi-winhttp-owner".to_owned())
        .spawn(move || run_owner(endpoint, body, owner_message_tx, command_rx, result_tx))
        .map_err(|_| TransportError::OwnerDisconnected)?;
    Ok(AsyncRequest {
        command_tx,
        result_rx,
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
    callback_frames: usize,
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
                callback_frames: 0,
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

    fn admit_callback(&self, events: Sender<OwnerMessage>) -> Option<CallbackFrame<'_>> {
        let mut state = self.state.lock().ok()?;
        state.callback_frames += 1;
        Some(CallbackFrame {
            lifecycle: self,
            events,
            resource: FrameResource::None,
        })
    }

    fn observe_terminal(&self) {
        if let Ok(mut state) = self.state.lock() {
            state.terminal = true;
        }
    }

    fn can_reclaim(&self) -> bool {
        self.state
            .lock()
            .map(|state| state.terminal && state.api_frames == 0 && state.callback_frames == 0)
            .unwrap_or(false)
    }

    #[cfg(test)]
    fn counts(&self) -> (usize, usize, bool, bool) {
        self.state
            .lock()
            .map(|state| {
                (
                    state.api_frames,
                    state.callback_frames,
                    state.closing,
                    state.terminal,
                )
            })
            .unwrap_or_default()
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

struct CallbackFrame<'a> {
    lifecycle: &'a Lifecycle,
    events: Sender<OwnerMessage>,
    resource: FrameResource,
}

impl CallbackFrame<'_> {
    fn with_resource(mut self, resource: FrameResource) -> Self {
        self.resource = resource;
        self
    }
}

struct CallbackContext {
    events: Sender<OwnerMessage>,
    lifecycle: Lifecycle,
    terminal_sent: AtomicBool,
}

struct Owner {
    endpoint: LocalEndpoint,
    request_body: Vec<u8>,
    events: Receiver<OwnerMessage>,
    result_tx: Sender<Result<HttpResponse, TransportError>>,
    session: *mut c_void,
    connect: *mut c_void,
    request: *mut c_void,
    context: Option<Box<CallbackContext>>,
    status_code: Option<u32>,
    content_length: Option<usize>,
    response_body: Vec<u8>,
    read_buffer: Option<Vec<u8>>,
    pending_read: Option<PendingRead>,
    close_error: Option<TransportError>,
    cancelled: bool,
    result_sent: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum PendingRead {
    CloseSuccess,
    CloseError,
    ReadAgain,
}

fn run_owner(
    endpoint: LocalEndpoint,
    body: Vec<u8>,
    message_tx: Sender<OwnerMessage>,
    message_rx: Receiver<OwnerMessage>,
    result_tx: Sender<Result<HttpResponse, TransportError>>,
) {
    let setup = Owner::setup(endpoint, body, message_tx, message_rx, result_tx.clone());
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
        endpoint: LocalEndpoint,
        body: Vec<u8>,
        message_tx: Sender<OwnerMessage>,
        message_rx: Receiver<OwnerMessage>,
        result_tx: Sender<Result<HttpResponse, TransportError>>,
    ) -> Result<Self, TransportError> {
        let agent = wide("Lingxi-WinHttp/1.0");
        let host = wide(&endpoint.host);
        let method = wide("POST");
        let path = wide(&endpoint.path);
        let headers = wide("Content-Type: application/json\r\n");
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
            events: message_rx,
            result_tx,
            session,
            connect: ptr::null_mut(),
            request: ptr::null_mut(),
            context: None,
            status_code: None,
            content_length: None,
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
                WINHTTP_OPEN_REQUEST_FLAGS(0),
            )
        };
        if owner.request.is_null() {
            owner.close_parents();
            return Err(TransportError::Setup(
                "WinHttpOpenRequest",
                last_error_code(),
            ));
        }
        let context = Box::new(CallbackContext {
            events: message_tx,
            lifecycle: Lifecycle::new(),
            terminal_sent: AtomicBool::new(false),
        });
        let context_ptr = Box::into_raw(context);
        owner.context = Some(unsafe { Box::from_raw(context_ptr) });
        let context_bytes = (context_ptr as usize).to_ne_bytes();
        if let Err(error) = unsafe {
            WinHttpSetOption(
                Some(owner.request as *const c_void),
                WINHTTP_OPTION_CONTEXT_VALUE,
                Some(&context_bytes),
            )
        } {
            owner.context = None;
            owner.close_handles();
            return Err(TransportError::Setup(
                "WinHttpSetOption(context)",
                error_code(&error),
            ));
        }
        unsafe {
            WinHttpSetStatusCallback(
                owner.request,
                Some(status_callback),
                WINHTTP_CALLBACK_FLAG_ALL_NOTIFICATIONS,
                0,
            )
        };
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
            unsafe {
                WinHttpSendRequest(
                    owner.request,
                    Some(&headers[..headers.len() - 1]),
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
            Event::RequestError(code) => {
                if !self.cancelled {
                    self.close_with_error(TransportError::WinHttp("WinHttp request", code));
                }
            }
            Event::HandleClosing => {}
            Event::FrameReleased(resource) => {
                if resource == FrameResource::ReadBuffer {
                    self.read_buffer = None;
                    if let Some(action) = self.pending_read.take() {
                        match action {
                            PendingRead::CloseSuccess => self.close_request(),
                            PendingRead::CloseError => self.close_request(),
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
            .is_some_and(|length| length > MAX_RESPONSE_BODY_BYTES)
        {
            self.close_with_error(TransportError::ResponseBodyTooLarge);
        } else {
            self.issue_read();
        }
    }

    fn issue_read(&mut self) {
        let remaining = MAX_RESPONSE_BODY_BYTES.saturating_sub(self.response_body.len());
        if remaining == 0 {
            self.close_with_error(TransportError::ResponseBodyTooLarge);
            return;
        }
        let buffer = vec![0u8; remaining.min(16 * 1024)];
        let pointer = buffer.as_ptr() as *mut c_void;
        let length = buffer.len() as u32;
        self.read_buffer = Some(buffer);
        let Some(context) = self.context.as_ref() else {
            return;
        };
        let Some(_frame) = context.lifecycle.admit_api() else {
            return;
        };
        let result = unsafe { WinHttpReadData(self.request, pointer, length, ptr::null_mut()) };
        drop(_frame);
        if let Err(error) = result {
            if !is_pending(&error) {
                self.read_buffer = None;
                self.close_with_error(TransportError::WinHttp(
                    "WinHttpReadData",
                    error_code(&error),
                ));
            }
        }
    }

    fn read_complete(&mut self, bytes: Vec<u8>) {
        let capacity = self.read_buffer.as_ref().map(Vec::len).unwrap_or(0);
        if bytes.len() > capacity
            || self.response_body.len() + bytes.len() > MAX_RESPONSE_BODY_BYTES
        {
            self.pending_read = Some(PendingRead::CloseError);
            self.close_error = Some(TransportError::ResponseBodyTooLarge);
            return;
        }
        self.response_body.extend_from_slice(&bytes);
        let complete = bytes.is_empty()
            || self
                .content_length
                .is_some_and(|length| self.response_body.len() >= length)
            || self.response_body.len() == MAX_RESPONSE_BODY_BYTES;
        self.pending_read = Some(if complete {
            if self.response_body.len() == MAX_RESPONSE_BODY_BYTES
                && !self
                    .content_length
                    .is_some_and(|length| length <= MAX_RESPONSE_BODY_BYTES)
            {
                PendingRead::CloseError
            } else {
                PendingRead::CloseSuccess
            }
        } else {
            PendingRead::ReadAgain
        });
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
        self.context = None;
        self.request = ptr::null_mut();
        self.close_parents();
        self.send_result();
        true
    }

    fn context_is_reclaimable(&self) -> bool {
        self.context
            .as_ref()
            .is_some_and(|context| context.lifecycle.can_reclaim())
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
        if self.context.is_some() {
            self.context = None;
        }
        self.close_handles();
    }
}

impl Drop for CallbackFrame<'_> {
    fn drop(&mut self) {
        if let Ok(mut state) = self.lifecycle.state.lock() {
            state.callback_frames = state.callback_frames.saturating_sub(1);
        }
        let _ = self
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
    if context_value == 0 {
        return;
    }
    let context = unsafe { &*(context_value as *const CallbackContext) };
    let Some(frame) = context.lifecycle.admit_callback(context.events.clone()) else {
        return;
    };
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
            let bytes = if information_length == 0 {
                Vec::new()
            } else if information.is_null() {
                Vec::new()
            } else {
                unsafe {
                    std::slice::from_raw_parts(
                        information.cast::<u8>(),
                        information_length as usize,
                    )
                    .to_vec()
                }
            };
            let _ = context
                .events
                .send(OwnerMessage::Event(Event::ReadComplete(bytes)));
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

    fn loopback_server(
        response: &'static [u8],
        hold_open: bool,
    ) -> (u16, std::thread::JoinHandle<Vec<u8>>) {
        let listener = TcpListener::bind(("127.0.0.1", 0)).expect("bind loopback");
        let port = listener.local_addr().expect("local address").port();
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
            stream.write_all(response).expect("write response");
            if hold_open {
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
            false,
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
    fn loopback_redirect_is_returned_without_following() {
        let (port, server) = loopback_server(
            b"HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1/secret\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            false,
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
    fn loopback_response_body_cap_is_enforced_before_reading_body() {
        let (port, server) = loopback_server(
            b"HTTP/1.1 200 OK\r\nContent-Length: 65537\r\nConnection: close\r\n\r\n",
            false,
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
        let (port, server) = loopback_server(response, false);
        let result = start_post(&format!("http://127.0.0.1:{port}/large-header"), b"{}")
            .expect("start")
            .wait();
        assert_eq!(result, Err(TransportError::ResponseHeadersTooLarge));
        let _ = server.join().expect("server thread");
    }
    #[test]
    fn cancellation_completes_while_read_is_pending() {
        let (port, server) = loopback_server(
            b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 1024\r\nConnection: keep-alive\r\n\r\n",
            true,
        );
        let request =
            start_post(&format!("http://127.0.0.1:{port}/blocked"), b"{}").expect("start");
        std::thread::sleep(Duration::from_millis(50));
        let cancel_result = request.cancel();
        let result = request.wait();
        assert!(
            cancel_result.is_ok(),
            "cancel result: {cancel_result:?}; final result: {result:?}"
        );
        assert_eq!(result, Err(TransportError::Cancelled));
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
    }

    #[test]
    fn lifecycle_keeps_context_until_nested_api_and_callback_frames_quiesce() {
        let lifecycle = Lifecycle::new();
        let api = lifecycle.admit_api().expect("api admission");
        let callback = lifecycle
            .admit_callback(mpsc::channel().0)
            .expect("callback admission");
        assert!(!lifecycle.begin_close());
        drop(callback);
        assert_eq!(lifecycle.counts(), (1, 0, false, false));
        drop(api);
        assert!(lifecycle.begin_close());
        let close = lifecycle.admit_close_api().expect("close admission");
        lifecycle.observe_terminal();
        assert!(!lifecycle.can_reclaim());
        drop(close);
        assert!(lifecycle.can_reclaim());
    }

    #[test]
    fn callback_frame_releases_read_buffer_after_callback_frame_quiesces() {
        let lifecycle = Lifecycle::new();
        let (events, received) = mpsc::channel();
        let callback = lifecycle
            .admit_callback(events)
            .expect("callback admission")
            .with_resource(FrameResource::ReadBuffer);
        assert_eq!(lifecycle.counts(), (0, 1, false, false));
        drop(callback);
        assert_eq!(lifecycle.counts(), (0, 0, false, false));
        assert!(matches!(
            received.recv().expect("frame release event"),
            OwnerMessage::Event(Event::FrameReleased(FrameResource::ReadBuffer))
        ));
    }
    #[test]
    fn late_callback_after_cancel_keeps_context_until_frame_release() {
        let lifecycle = Lifecycle::new();
        assert!(lifecycle.begin_close());
        let (events, received) = mpsc::channel();
        let callback = lifecycle
            .admit_callback(events)
            .expect("late callback admission");
        lifecycle.observe_terminal();
        assert!(!lifecycle.can_reclaim());
        drop(callback);
        assert!(lifecycle.can_reclaim());
        assert!(matches!(
            received.recv().expect("late frame release"),
            OwnerMessage::Event(Event::FrameReleased(FrameResource::None))
        ));
    }
    #[test]
    fn close_admission_blocks_late_api_and_terminal_is_idempotent() {
        let lifecycle = Lifecycle::new();
        assert!(lifecycle.begin_close());
        assert!(lifecycle.admit_api().is_none());
        assert!(lifecycle.admit_close_api().is_some());
        lifecycle.observe_terminal();
        lifecycle.observe_terminal();
        assert_eq!(lifecycle.counts().3, true);
    }
}
