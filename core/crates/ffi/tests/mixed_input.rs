//! Public host ABI keeps mixed-input ordering and selection identical to Engine.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use core::{mem::size_of, ptr, slice};

use engine::{Base, CandidateKind, Engine, EngineConfig, EnglishIndex, InputScheme, KeyEvent};
use ffi::abi::{
    LX_ABI_VERSION, LX_CAND_FLAG_ENGLISH, LX_CAND_KIND_CHAR, LX_CAND_KIND_COMPLETION,
    LX_CAND_KIND_RAW, LX_CAND_KIND_SENTENCE, LX_CAND_KIND_WORD, LX_EV_CHAR, LX_EV_MOVE_PAGE,
    LX_EV_MOVE_SELECTION, LX_EV_SELECT, LX_EV_SPACE, LX_HOST_CONFIG_VERSION,
    LX_MAX_CANDIDATES_LIMIT, LxBytes, LxEvent, LxFrame, LxHostConfig, LxStatus,
};
use ffi::host::{LxHost, lx_host_create, lx_host_destroy, lx_host_process};

const CHINESE: &str = "安\tan\t9000\n案\tan\t8000\n岸\tan\t7000\n按\tan\t6000\n暗\tan\t5000\n鞍\tan\t4000\n庵\tan\t3000\n氨\tan\t2000\n俺\tan\t1000\n胺\tan\t500\n我\two\t400\n";

fn bytes(text: &str) -> LxBytes {
    LxBytes {
        ptr: text.as_ptr(),
        len: text.len() as u32,
        _pad: 0,
    }
}

fn resource() -> String {
    let rows: String = ["an", "app", "application", "net", "wall"]
        .iter()
        .map(|word| format!("\n{word}\t{word}\t9000\tmeasured\ttest\tenglish"))
        .collect();
    format!("{}{rows}", engine::ENGLISH_RESOURCE_HEADER)
}

struct Host(*mut LxHost);
impl Host {
    fn new(scheme: u32, english: bool) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let dict = dir.path().join("sample.lx");
        Base::from_tsv(CHINESE)
            .unwrap()
            .dict
            .save(&dict, 1)
            .unwrap();
        let english_path = dir.path().join("english.tsv");
        std::fs::write(&english_path, resource()).unwrap();
        let config = LxHostConfig {
            size: size_of::<LxHostConfig>() as u32,
            version: LX_HOST_CONFIG_VERSION,
            dict_path: bytes(dict.to_str().unwrap()),
            learn_dir: bytes(""),
            page_size: 9,
            scheme,
            jianpin_enabled: 1,
            max_candidates: LX_MAX_CANDIDATES_LIMIT,
            fuzzy_mask: 0,
            reserved0: 0,
            reserved1: 0,
            english_path: bytes(if english {
                english_path.to_str().unwrap()
            } else {
                ""
            }),
        };
        let mut host = ptr::null_mut();
        assert_eq!(unsafe { lx_host_create(&config, &mut host) }, LxStatus::Ok);
        Self(host)
    }

    fn process(&self, kind: u32, arg0: u64, arg1: u64) -> LxFrame {
        let event = LxEvent {
            size: size_of::<LxEvent>() as u32,
            version: LX_ABI_VERSION,
            kind,
            flags: 0,
            now_ms: 0,
            arg0,
            arg1,
        };
        let mut frame = ptr::null();
        assert_eq!(
            unsafe { lx_host_process(self.0, &event, &mut frame) },
            LxStatus::Ok
        );
        unsafe { *frame }
    }

    fn type_keys(&self, keys: &str) -> LxFrame {
        keys.bytes()
            .fold(None, |_, key| {
                Some(self.process(LX_EV_CHAR, u64::from(key), 0))
            })
            .unwrap()
    }
}
impl Drop for Host {
    fn drop(&mut self) {
        unsafe { lx_host_destroy(self.0) };
    }
}

fn text(value: LxBytes) -> String {
    if value.len == 0 {
        return String::new();
    }
    String::from_utf8(unsafe { slice::from_raw_parts(value.ptr, value.len as usize) }.to_vec())
        .unwrap()
}

fn candidates(frame: &LxFrame) -> Vec<(String, u32, u32, u32)> {
    if frame.candidate_count == 0 {
        return Vec::new();
    }
    unsafe { slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize) }
        .iter()
        .map(|c| (text(c.text), c.kind, c.flags, c.key_span))
        .collect()
}

fn direct(scheme: &str, keys: &str) -> Vec<(String, u32, u32, u32)> {
    let base = Base::from_tsv(CHINESE)
        .unwrap()
        .with_english(EnglishIndex::from_bytes(resource().as_bytes()).unwrap());
    let mut engine = Engine::new(
        base,
        EngineConfig::new(InputScheme::by_name(scheme).unwrap()),
    );
    for key in keys.bytes() {
        engine.handle(KeyEvent::Char(key));
    }
    engine
        .candidates(0, usize::MAX)
        .iter()
        .map(|c| {
            let (kind, flags) = match c.kind {
                CandidateKind::Sentence => (LX_CAND_KIND_SENTENCE, 0),
                CandidateKind::Word => (LX_CAND_KIND_WORD, 0),
                CandidateKind::Char => (LX_CAND_KIND_CHAR, 0),
                CandidateKind::Raw => (LX_CAND_KIND_RAW, 0),
                CandidateKind::Completion => (LX_CAND_KIND_COMPLETION, 0),
                CandidateKind::English => (LX_CAND_KIND_WORD, LX_CAND_FLAG_ENGLISH),
            };
            (
                engine.resolve(&c.text).to_owned(),
                kind,
                flags,
                u32::from(c.key_span),
            )
        })
        .collect()
}

#[test]
fn english_identity_order_and_selection_match_engine() {
    for (code, scheme) in [(0, "quanpin"), (1, "xiaohe")] {
        for word in ["app", "net", "application", "wall"] {
            for select in [LX_EV_SPACE, LX_EV_SELECT] {
                let host = Host::new(code, true);
                let frame = host.type_keys(word);
                let expected = direct(scheme, word);
                assert_eq!(candidates(&frame), expected[..expected.len().min(9)]);
                assert_eq!(expected[0].0, word);
                assert_eq!(expected[0].2, LX_CAND_FLAG_ENGLISH);
                assert_eq!(text(host.process(select, 0, 0).commit), word);
            }
        }
    }
}

#[test]
fn english_on_second_page_never_overtakes_exact_chinese() {
    for select in [LX_EV_SPACE, LX_EV_SELECT] {
        let host = Host::new(0, true);
        let first = host.type_keys("an");
        let expected = direct("quanpin", "an");
        assert_eq!(candidates(&first), expected[..9]);
        assert!(expected[..10].iter().all(|c| c.2 == 0));
        assert_eq!(expected[10].0, "an");
        assert_eq!(expected[10].2, LX_CAND_FLAG_ENGLISH);
        let page = host.process(LX_EV_MOVE_PAGE, 0, 1);
        assert_eq!(page.window_start, 9);
        assert_eq!(candidates(&page), expected[9..]);
        let highlighted = host.process(LX_EV_MOVE_SELECTION, 0, 1);
        assert_eq!(highlighted.highlight, 10);
        assert_eq!(
            text(
                host.process(select, if select == LX_EV_SELECT { 10 } else { 0 }, 0)
                    .commit
            ),
            "an"
        );
    }
}

#[test]
fn missing_resource_preserves_raw_selection_and_filters_mixed_paths() {
    for scheme in [0, 1] {
        let host = Host::new(scheme, false);
        let frame = host.type_keys("awo");
        let list = candidates(&frame);
        assert!(list.iter().all(|c| c.2 & LX_CAND_FLAG_ENGLISH == 0));
        assert!(
            list.iter()
                .all(|c| !(c.0.contains('我') && c.0.chars().any(|x| x.is_ascii_alphabetic())))
        );
        let raw = list.iter().position(|c| c.0 == "awo").unwrap();
        assert_eq!(
            text(host.process(LX_EV_SELECT, raw as u64, 0).commit),
            "awo"
        );
    }
}
