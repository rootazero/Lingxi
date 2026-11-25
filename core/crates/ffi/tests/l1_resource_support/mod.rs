//! Shared opt-in production-resource helpers for L1 acceptance tests.
#![allow(clippy::unwrap_used, clippy::expect_used, dead_code)]

use ffi::{abi::*, host::*};
use std::{
    mem::size_of,
    path::{Path, PathBuf},
    ptr,
};

#[derive(Debug, Clone)]
pub struct Resources {
    pub base: PathBuf,
    pub domain: PathBuf,
}

pub fn require_real_resources(
    base: Option<PathBuf>,
    domain: Option<PathBuf>,
    required: bool,
) -> Result<Resources, String> {
    match (base, domain) {
        (Some(base), Some(domain))
            if base.is_absolute() && domain.is_absolute() && base.is_file() && domain.is_file() =>
        {
            Ok(Resources { base, domain })
        }
        _ if required => Err(
            "required LINGXI_L1_BASE/LINGXI_L1_DOMAIN absolute resource files are missing".into(),
        ),
        _ => Err("production resources are not configured".into()),
    }
}

pub fn resources() -> Option<Resources> {
    let base = std::env::var_os("LINGXI_L1_BASE").map(PathBuf::from);
    let domain = std::env::var_os("LINGXI_L1_DOMAIN").map(PathBuf::from);
    match require_real_resources(
        base,
        domain,
        std::env::var("LINGXI_REQUIRE_REAL_RESOURCES").as_deref() == Ok("1"),
    ) {
        Ok(resources) => {
            eprintln!(
                "REAL_RESOURCES base={} domain={}",
                resources.base.display(),
                resources.domain.display()
            );
            Some(resources)
        }
        Err(error) if std::env::var("LINGXI_REQUIRE_REAL_RESOURCES").as_deref() == Ok("1") => {
            panic!("{error}")
        }
        Err(error) => {
            eprintln!("SKIP production resources: {error}; this skip is not acceptance");
            None
        }
    }
}

fn bytes(text: &str) -> LxBytes {
    LxBytes {
        ptr: text.as_ptr(),
        len: text.len() as u32,
        _pad: 0,
    }
}

fn event(kind: u32, arg: u64) -> LxEvent {
    LxEvent {
        size: size_of::<LxEvent>() as u32,
        version: LX_ABI_VERSION,
        kind,
        flags: 0,
        now_ms: 1,
        arg0: arg,
        arg1: 0,
    }
}

#[derive(Debug, Clone)]
pub struct Candidate {
    pub text: String,
    pub kind: u32,
    pub source: u32,
}

pub struct Host(*mut LxHost);

impl Host {
    pub fn new(resources: &Resources, learn: &Path, scheme: u32) -> Self {
        let mut config = crate::ai_host_support::config_with_learn(&resources.base, learn);
        config.scheme = scheme;
        config.page_size = 8;
        let mut host = ptr::null_mut();
        assert_eq!(
            unsafe {
                lx_host_create_with_domain(
                    &config,
                    bytes(resources.domain.to_str().unwrap()),
                    &mut host,
                )
            },
            LxStatus::Ok
        );
        Self(host)
    }

    fn process_frame(&self, kind: u32, arg: u64, active: bool) -> (*const LxFrame, Vec<Candidate>) {
        let mut frame = ptr::null();
        assert_eq!(
            unsafe {
                lx_host_process_with_selection_intent(
                    self.0,
                    &event(kind, arg),
                    u32::from(active),
                    &mut frame,
                )
            },
            LxStatus::Ok
        );
        (frame, Self::copy(frame))
    }

    pub fn process(&self, kind: u32, arg: u64, active: bool) -> Vec<Candidate> {
        self.process_frame(kind, arg, active).1
    }

    fn copy(frame: *const LxFrame) -> Vec<Candidate> {
        let frame = unsafe { &*frame };
        if frame.candidate_count == 0 {
            return vec![];
        }
        unsafe { std::slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize) }
            .iter()
            .map(|candidate| Candidate {
                text: String::from_utf8(
                    unsafe {
                        std::slice::from_raw_parts(candidate.text.ptr, candidate.text.len as usize)
                    }
                    .to_vec(),
                )
                .unwrap(),
                kind: candidate.kind,
                source: candidate.source,
            })
            .collect()
    }

    pub fn feed(&self, keys: &str) -> Vec<Candidate> {
        let mut frame = vec![];
        for byte in keys.bytes() {
            frame = self.process(LX_EV_CHAR, u64::from(byte), false);
        }
        frame
    }

    pub fn choose(&self, candidates: &[Candidate], text: &str, active: bool) {
        let index = candidates
            .iter()
            .position(|candidate| candidate.text == text)
            .unwrap_or_else(|| panic!("missing {text}: {candidates:?}"));
        self.process(LX_EV_SELECT, index as u64, active);
    }

    pub fn commit_text(&self, candidates: &[Candidate], text: &str, active: bool) -> String {
        let index = candidates
            .iter()
            .position(|candidate| candidate.text == text)
            .unwrap_or_else(|| panic!("missing {text}: {candidates:?}"));
        let (frame_ptr, _) = self.process_frame(LX_EV_SELECT, index as u64, active);
        let frame = unsafe { &*frame_ptr };
        String::from_utf8(
            unsafe { std::slice::from_raw_parts(frame.commit.ptr, frame.commit.len as usize) }
                .to_vec(),
        )
        .unwrap()
    }

    pub fn reset(&self) {
        self.process(LX_EV_RESET, 0, false);
    }

    #[allow(dead_code)] // This helper module is also compiled by the other resource probes.
    pub fn set_selection_threshold(&self, threshold: u32) {
        assert_eq!(
            unsafe { lx_host_set_selection_threshold(self.0, threshold) },
            LxStatus::Ok
        );
    }

    pub fn persist(&self) {
        assert_eq!(unsafe { lx_host_persist(self.0) }, LxStatus::Ok);
    }
}

impl Drop for Host {
    fn drop(&mut self) {
        if !std::thread::panicking() {
            unsafe { lx_host_destroy(self.0) };
        }
    }
}
