//! Public host ABI keeps mixed-input ordering and selection identical to Engine.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use core::{mem::size_of, ptr, slice};

use engine::{
    Base, CandidateKind, EMOJI_RESOURCE_HEADER, EmojiIndex, Engine, EngineConfig, EnglishIndex,
    InputScheme, KeyEvent,
};
use ffi::abi::{
    LX_ABI_VERSION, LX_CAND_FLAG_ENGLISH, LX_CAND_KIND_CHAR, LX_CAND_KIND_COMPLETION,
    LX_CAND_KIND_EMOJI, LX_CAND_KIND_RAW, LX_CAND_KIND_SENTENCE, LX_CAND_KIND_WORD,
    LX_CAND_SOURCE_OWNED, LX_EV_CHAR, LX_EV_MOVE_PAGE, LX_EV_MOVE_SELECTION, LX_EV_SELECT,
    LX_EV_SPACE, LX_HOST_CONFIG_VERSION, LX_MAX_CANDIDATES_LIMIT, LxBytes, LxEvent, LxFrame,
    LxHostConfig, LxSliceRequest, LxStatus,
};
use ffi::host::{LxHost, lx_host_create, lx_host_destroy, lx_host_process, lx_host_query_slice};

const CHINESE: &str = "安\tan\t9000\n案\tan\t8000\n岸\tan\t7000\n按\tan\t6000\n暗\tan\t5000\n鞍\tan\t4000\n庵\tan\t3000\n氨\tan\t2000\n俺\tan\t1000\n胺\tan\t500\n我\two\t400\n";
/// `app` maps through English; `胺` is the 10th Chinese `an` source, so its emoji lands on page 2.
const EMOJI: &[(&str, &str)] = &[("app", "📱"), ("胺", "🧪")];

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

fn emoji_resource() -> String {
    EMOJI
        .iter()
        .fold(EMOJI_RESOURCE_HEADER.to_owned(), |text, (word, value)| {
            format!("{text}\n{word}\t{value}")
        })
}

/// How the v5 host config supplies the optional emoji resource.
#[derive(Clone, Copy)]
enum EmojiPath {
    None,
    Valid,
    Missing,
    Malformed,
    Relative,
    NullPointer,
    InvalidUtf8,
}

#[derive(Clone, Copy)]
struct Options {
    english: bool,
    emoji: EmojiPath,
    english_enabled: u32,
    emoji_enabled: u32,
}

const ENGLISH_ONLY: Options = Options {
    english: true,
    emoji: EmojiPath::None,
    english_enabled: 1,
    emoji_enabled: 1,
};
const ALL: Options = Options {
    emoji: EmojiPath::Valid,
    ..ENGLISH_ONLY
};

struct Host(*mut LxHost);
impl Host {
    fn new(scheme: u32, english: bool) -> Self {
        Self::with(
            scheme,
            Options {
                english,
                ..ENGLISH_ONLY
            },
        )
    }

    fn with(scheme: u32, options: Options) -> Self {
        let dir = tempfile::tempdir().unwrap();
        let dict = dir.path().join("sample.lx");
        Base::from_tsv(CHINESE)
            .unwrap()
            .dict
            .save(&dict, 1)
            .unwrap();
        let english_path = dir.path().join("english.tsv");
        std::fs::write(&english_path, resource()).unwrap();
        let emoji_path = dir.path().join("emoji.tsv");
        std::fs::write(&emoji_path, emoji_resource()).unwrap();
        let malformed = dir.path().join("malformed.tsv");
        std::fs::write(&malformed, "# not-an-emoji-resource\napp\t📱").unwrap();
        let missing = dir.path().join("missing.tsv");
        let invalid_utf8 = [b'/', 0xff, b'x'];
        let emoji = match options.emoji {
            EmojiPath::None => bytes(""),
            EmojiPath::Valid => bytes(emoji_path.to_str().unwrap()),
            EmojiPath::Missing => bytes(missing.to_str().unwrap()),
            EmojiPath::Malformed => bytes(malformed.to_str().unwrap()),
            EmojiPath::Relative => bytes("emoji.tsv"),
            EmojiPath::NullPointer => LxBytes {
                ptr: ptr::null(),
                len: 4,
                _pad: 0,
            },
            EmojiPath::InvalidUtf8 => LxBytes {
                ptr: invalid_utf8.as_ptr(),
                len: invalid_utf8.len() as u32,
                _pad: 0,
            },
        };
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
            english_path: bytes(if options.english {
                english_path.to_str().unwrap()
            } else {
                ""
            }),
            emoji_path: emoji,
            english_candidates_enabled: options.english_enabled,
            emoji_candidates_enabled: options.emoji_enabled,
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

    /// Full current candidate table through the public slice ABI.
    fn slice(&self, frame: &LxFrame) -> Vec<(String, u32, u32, u32, u32)> {
        let request = LxSliceRequest {
            size: size_of::<LxSliceRequest>() as u32,
            version: LX_ABI_VERSION,
            expected_generation: frame.generation,
            start: 0,
            // Slice requests are capped at the 45-candidate view window.
            limit: 45,
            flags: 0,
            reserved0: 0,
        };
        let mut out = ptr::null();
        assert_eq!(
            unsafe { lx_host_query_slice(self.0, &request, &mut out) },
            LxStatus::Ok
        );
        let result = unsafe { &*out };
        if result.count == 0 {
            return Vec::new();
        }
        unsafe { slice::from_raw_parts(result.items, result.count as usize) }
            .iter()
            .map(|c| (text(c.text), c.kind, c.flags, c.key_span, c.source))
            .collect()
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
    sourced(frame)
        .into_iter()
        .map(|(text, kind, flags, span, _)| (text, kind, flags, span))
        .collect()
}

fn sourced(frame: &LxFrame) -> Vec<(String, u32, u32, u32, u32)> {
    if frame.candidate_count == 0 {
        return Vec::new();
    }
    unsafe { slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize) }
        .iter()
        .map(|c| (text(c.text), c.kind, c.flags, c.key_span, c.source))
        .collect()
}

fn direct(scheme: &str, keys: &str) -> Vec<(String, u32, u32, u32)> {
    direct_with(scheme, keys, false)
}

fn direct_with(scheme: &str, keys: &str, emoji: bool) -> Vec<(String, u32, u32, u32)> {
    let base = Base::from_tsv(CHINESE)
        .unwrap()
        .with_english(EnglishIndex::from_bytes(resource().as_bytes()).unwrap());
    let base = if emoji {
        base.with_emoji(EmojiIndex::parse(&emoji_resource()).unwrap())
    } else {
        base
    };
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
                CandidateKind::Emoji => (LX_CAND_KIND_EMOJI, 0),
                CandidateKind::PersonalExpression { .. } => {
                    (ffi::abi::LX_CAND_KIND_PERSONAL_EXPRESSION, 0)
                }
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

fn kinds(list: &[(String, u32, u32, u32)], kind: u32) -> Vec<&str> {
    list.iter()
        .filter(|c| c.1 == kind)
        .map(|c| c.0.as_str())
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
        // Two unsupported syllables also remain raw with bounded correction enabled.
        let frame = host.type_keys("vvvv");
        let list = candidates(&frame);
        assert!(list.iter().all(|c| c.2 & LX_CAND_FLAG_ENGLISH == 0));
        assert!(
            list.iter()
                .all(|c| !(c.0.contains('我') && c.0.chars().any(|x| x.is_ascii_alphabetic())))
        );
        let raw = list.iter().position(|c| c.0 == "vvvv").unwrap();
        assert_eq!(
            text(host.process(LX_EV_SELECT, raw as u64, 0).commit),
            "vvvv"
        );
    }
}

#[test]
fn emoji_frame_and_slice_are_owned_kind_five_without_english_flag() {
    for (code, scheme) in [(0, "quanpin"), (1, "xiaohe")] {
        let host = Host::with(code, ALL);
        let frame = host.type_keys("app");
        let expected = direct_with(scheme, "app", true);
        assert_eq!(candidates(&frame), expected[..expected.len().min(9)]);
        let frame_items = sourced(&frame);
        let slice_items = host.slice(&frame);
        for items in [&frame_items[..], &slice_items[..]] {
            let emoji = items.iter().find(|c| c.1 == LX_CAND_KIND_EMOJI).unwrap();
            assert_eq!(emoji.0, "📱");
            assert_eq!(emoji.4, LX_CAND_SOURCE_OWNED);
            assert_eq!(emoji.2 & LX_CAND_FLAG_ENGLISH, 0);
            // Exact English remains WORD + English and suppresses same-prefix completions.
            let english = items.iter().find(|c| c.0 == "app").unwrap();
            assert_eq!(
                (english.1, english.2),
                (LX_CAND_KIND_WORD, LX_CAND_FLAG_ENGLISH)
            );
            assert!(items.iter().all(|c| c.0 != "application"));
        }
        let index = frame_items
            .iter()
            .position(|c| c.1 == LX_CAND_KIND_EMOJI)
            .unwrap();
        assert_eq!(
            frame_items[index - 1].0,
            "app",
            "emoji follows its English source"
        );
        assert_eq!(
            text(host.process(LX_EV_SELECT, index as u64, 0).commit),
            "📱"
        );
    }
}

#[test]
fn emoji_on_second_page_is_stable_across_refresh_paging_and_selection() {
    for select in [LX_EV_SPACE, LX_EV_SELECT] {
        let host = Host::with(0, ALL);
        let first = host.type_keys("an");
        let expected = direct_with("quanpin", "an", true);
        let emoji = expected
            .iter()
            .position(|c| c.1 == LX_CAND_KIND_EMOJI)
            .unwrap();
        assert!(emoji >= 9, "fixture places emoji on the second page");
        assert_eq!(expected[emoji - 1].0, "胺");
        assert_eq!(expected[emoji].0, "🧪");
        assert_eq!(candidates(&first), expected[..9]);
        let refreshed = host.process(LX_EV_MOVE_SELECTION, 0, 0);
        assert_eq!(candidates(&refreshed), expected[..9]);
        let page = host.process(LX_EV_MOVE_PAGE, 0, 1);
        assert_eq!(page.window_start, 9);
        assert_eq!(candidates(&page), expected[9..]);
        assert_eq!(
            host.slice(&page)
                .iter()
                .map(|c| (c.0.clone(), c.1, c.2, c.3))
                .collect::<Vec<_>>(),
            expected
        );
        let highlighted = host.process(LX_EV_MOVE_SELECTION, 0, (emoji - 9) as u64);
        assert_eq!(highlighted.highlight as usize, emoji);
        assert_eq!(candidates(&highlighted), expected[9..]);
        let arg = if select == LX_EV_SELECT {
            emoji as u64
        } else {
            0
        };
        assert_eq!(text(host.process(select, arg, 0).commit), "🧪");
    }
}

#[test]
fn local_toggles_remove_only_their_candidate_family() {
    let no_english = Host::with(
        0,
        Options {
            english_enabled: 0,
            ..ALL
        },
    );
    let list = candidates(&no_english.type_keys("an"));
    assert!(list.iter().all(|c| c.2 & LX_CAND_FLAG_ENGLISH == 0));
    let all = no_english.slice(&no_english.process(LX_EV_MOVE_SELECTION, 0, 0));
    assert!(all.iter().any(|c| c.1 == LX_CAND_KIND_EMOJI && c.0 == "🧪"));

    let no_emoji = Host::with(
        0,
        Options {
            emoji_enabled: 0,
            ..ALL
        },
    );
    let list = candidates(&no_emoji.type_keys("app"));
    assert!(kinds(&list, LX_CAND_KIND_EMOJI).is_empty());
    assert_eq!(
        list[0],
        ("app".into(), LX_CAND_KIND_WORD, LX_CAND_FLAG_ENGLISH, 3)
    );
}

#[test]
fn unusable_emoji_path_only_disables_emoji() {
    for emoji in [
        EmojiPath::None,
        EmojiPath::Missing,
        EmojiPath::Malformed,
        EmojiPath::Relative,
        EmojiPath::NullPointer,
        EmojiPath::InvalidUtf8,
    ] {
        let host = Host::with(0, Options { emoji, ..ALL });
        let list = candidates(&host.type_keys("app"));
        assert!(kinds(&list, LX_CAND_KIND_EMOJI).is_empty());
        assert_eq!(list[0].0, "app");
        assert_eq!(list[0].2, LX_CAND_FLAG_ENGLISH);
        assert_eq!(text(host.process(LX_EV_SPACE, 0, 0).commit), "app");
        let list = candidates(&host.type_keys("wo"));
        assert_eq!(list[0].0, "我");
    }
}
