//! Opt-in production-resource acceptance through the public C ABI.
//! Only user-reported probes are expectations; all learning files are test-owned.
#![allow(clippy::unwrap_used, clippy::expect_used)]
#[allow(unused_imports)]
mod ai_host_support;
use ffi::{abi::*, host::*};
use std::{
    mem::size_of,
    path::{Path, PathBuf},
    ptr,
};

struct Resources {
    base: PathBuf,
    domain: PathBuf,
}
fn resources() -> Option<Resources> {
    let base = std::env::var_os("LINGXI_L1_BASE").map(PathBuf::from);
    let domain = std::env::var_os("LINGXI_L1_DOMAIN").map(PathBuf::from);
    match (base, domain) {
        (Some(base), Some(domain))
            if base.is_absolute() && domain.is_absolute() && base.is_file() && domain.is_file() =>
        {
            eprintln!(
                "REAL_RESOURCES base={} domain={}",
                base.display(),
                domain.display()
            );
            Some(Resources { base, domain })
        }
        _ => {
            assert_ne!(
                std::env::var("LINGXI_REQUIRE_REAL_RESOURCES").as_deref(),
                Ok("1"),
                "required LINGXI_L1_BASE/LINGXI_L1_DOMAIN absolute resource files are missing"
            );
            eprintln!(
                "SKIP production resources: set LINGXI_L1_BASE and LINGXI_L1_DOMAIN; this skip is not acceptance"
            );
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
#[derive(Debug)]
struct Candidate {
    text: String,
    kind: u32,
    source: u32,
}
struct Host(*mut LxHost);
impl Host {
    fn new(resources: &Resources, learn: &Path, scheme: u32) -> Self {
        let mut config = ai_host_support::config_with_learn(&resources.base, learn);
        config.scheme = scheme;
        config.page_size = 8;
        let mut host = ptr::null_mut();
        // SAFETY: Fixed-layout local config and paths live through the create call.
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
    fn process(&self, kind: u32, arg: u64, active: bool) -> Vec<Candidate> {
        let mut frame = ptr::null();
        // SAFETY: Exclusive live test handle; snapshot is copied before any subsequent call.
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
        Self::copy(frame)
    }
    fn copy(frame: *const LxFrame) -> Vec<Candidate> {
        // SAFETY: Latest host-owned frame, copied synchronously before the next handle call.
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
    fn feed(&self, keys: &str) -> Vec<Candidate> {
        let mut frame = vec![];
        for byte in keys.bytes() {
            frame = self.process(LX_EV_CHAR, u64::from(byte), false);
        }
        frame
    }
    fn choose(&self, candidates: &[Candidate], text: &str, active: bool) {
        let index = candidates
            .iter()
            .position(|candidate| candidate.text == text)
            .unwrap_or_else(|| panic!("missing {text}: {candidates:?}"));
        self.process(LX_EV_SELECT, index as u64, active);
    }
    fn reset(&self) {
        self.process(LX_EV_RESET, 0, false);
    }
    fn persist(&self) {
        // SAFETY: Exclusive live test-owned handle and isolated learning directory.
        assert_eq!(unsafe { lx_host_persist(self.0) }, LxStatus::Ok);
    }
}
impl Drop for Host {
    fn drop(&mut self) {
        if !std::thread::panicking() {
            // SAFETY: The fixture owns this handle and no calls remain active.
            unsafe { lx_host_destroy(self.0) };
        }
    }
}

#[test]
fn production_resources_incremental_and_cold_frequency_probes_both_schemes() {
    let Some(resources) = resources() else {
        return;
    };
    for (scheme, probes) in [
        (
            0,
            [
                ("chuandao", "传到"),
                ("chuandaoqiao", "船到桥头"),
                ("chuandaoqiaotou", "船到桥头"),
                ("shurufa", "输入法"),
                ("qingli", "清理"),
                ("dangqian", "当前"),
            ],
        ),
        (
            1,
            [
                ("irdc", "传到"),
                ("irdcqn", "船到桥头"),
                ("irdcqntz", "船到桥头"),
                ("uurufa", "输入法"),
                ("qkli", "清理"),
                ("dhqm", "当前"),
            ],
        ),
    ] {
        let dir = tempfile::tempdir().unwrap();
        let host = Host::new(&resources, dir.path(), scheme);
        for (ordinal, (keys, expected)) in probes.iter().enumerate() {
            let candidates = host.feed(keys);
            if ordinal == 0 {
                for text in ["传到", "传道", "传导"] {
                    assert!(
                        candidates
                            .iter()
                            .take(5)
                            .any(|candidate| candidate.text == text),
                        "{keys}: {candidates:?}"
                    );
                }
            } else if ordinal == 1 {
                let found = candidates
                    .iter()
                    .take(5)
                    .find(|candidate| candidate.text == *expected)
                    .unwrap();
                assert_eq!(found.kind, LX_CAND_KIND_COMPLETION);
            } else {
                assert_eq!(
                    candidates.first().unwrap().text,
                    *expected,
                    "scheme={scheme}, keys={keys}"
                );
            }
            eprintln!(
                "PROBE scheme={scheme} keys={keys} expected={expected} top5={:?}",
                candidates
                    .iter()
                    .take(5)
                    .map(|candidate| &candidate.text)
                    .collect::<Vec<_>>()
            );
            host.reset();
        }
    }
}

#[test]
fn production_resources_active_rounds_reverse_and_reopen_share_canonical_identity() {
    let Some(resources) = resources() else {
        return;
    };
    let dir = tempfile::tempdir().unwrap();
    let host = Host::new(&resources, dir.path(), 0);
    for _ in 0..2 {
        let items = host.feed("chuandao");
        host.choose(&items, "传道", true);
    }
    let items = host.feed("chuandao");
    assert_eq!(items[0].text, "传道");
    host.choose(&items, "传到", true);
    let items = host.feed("chuandao");
    assert_eq!(
        items[0].text, "传道",
        "one new challenger vote cannot replace an established habit"
    );
    host.choose(&items, "传到", true);
    host.persist();
    drop(host);
    let host = Host::new(&resources, dir.path(), 1);
    let items = host.feed("irdc");
    assert_eq!(
        items[0].text, "传到",
        "full pinyin and Xiaohe share the persisted canonical winner"
    );
    host.choose(&items, "传道", true);
    host.persist();
    drop(host);
    let host = Host::new(&resources, dir.path(), 0);
    let items = host.feed("chuandao");
    assert_eq!(
        items[0].text, "传到",
        "old historical votes cannot reclaim the lead"
    );
    host.choose(&items, "传道", true);
    let items = host.feed("chuandao");
    assert_eq!(items[0].text, "传道");
}

#[test]
fn production_resources_legacy_wrong_expression_cannot_defeat_an_established_static_owner() {
    let Some(resources) = resources() else {
        return;
    };
    for (scheme, keys) in [(0, "chuandaoqiaotou"), (1, "irdcqntz")] {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("expressions-v1.tsv"),
            "# learning v1 tick=1000\nchuan dao qiao tou\t传到敲头\t1000\t1000\n",
        )
        .unwrap();
        let host = Host::new(&resources, dir.path(), scheme);
        for _ in 0..2 {
            let items = host.feed(keys);
            host.choose(&items, "船到桥头", true);
        }
        let items = host.feed(keys);
        assert_eq!(items[0].text, "船到桥头");
        assert_eq!(
            items
                .iter()
                .filter(|candidate| candidate.text == "船到桥头")
                .count(),
            1
        );
        assert_eq!(items[0].kind, LX_CAND_KIND_WORD);
        assert_eq!(items[0].source, LX_CAND_SOURCE_STATIC);
        host.process(LX_EV_SPACE, 0, false);
        host.persist();
        drop(host);
        let host = Host::new(&resources, dir.path(), scheme);
        assert_eq!(host.feed(keys)[0].text, "船到桥头");
    }
}
