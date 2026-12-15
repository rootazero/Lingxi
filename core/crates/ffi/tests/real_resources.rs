//! Real product resources through the public host ABI: `data/out/base.lx`,
//! `english-words.tsv` and `emoji-annotations.tsv`, plus `data/levels/levels-en.tsv`.
//! The English pair is staged into one directory, as in an installed dictionary package,
//! so the index finds its sibling CEFR table exactly like the shipping host does.
//!
//! The resources are build outputs (gitignored). When any is absent every test prints an
//! explicit `SKIP real_resources: ...` line and returns; set `LINGXI_REQUIRE_REAL_RESOURCES=1`
//! to turn a missing resource into a failure instead.
#![allow(clippy::unwrap_used, clippy::expect_used)]
use core::{mem::size_of, ptr, slice};
use std::path::{Path, PathBuf};

use ffi::abi::{
    LX_ABI_VERSION, LX_CAND_FLAG_ENGLISH, LX_CAND_KIND_CHAR, LX_CAND_KIND_COMPLETION,
    LX_CAND_KIND_EMOJI, LX_CAND_KIND_SENTENCE, LX_CAND_KIND_WORD, LX_EV_CHAR, LX_EV_SELECT,
    LX_HOST_CONFIG_VERSION, LX_MAX_CANDIDATES_LIMIT, LxBytes, LxEvent, LxFrame, LxHostConfig,
    LxStatus,
};
use ffi::host::{LxHost, lx_host_create, lx_host_destroy, lx_host_persist, lx_host_process};
use learning::testkit::read_table;
use pinyin::{BuiltinDoublePinyin, DoublePinyinScheme, syllable};

/// Approved screenshot table (spec §6.2): Chinese source, its syllables, expected emoji.
const CHINESE_EMOJI: &[(&str, &[&str], &str)] = &[
    ("哈哈", &["ha", "ha"], "😄"),
    ("高兴", &["gao", "xing"], "😊"),
    ("可爱", &["ke", "ai"], "🐶"),
    ("水果", &["shui", "guo"], "🍉"),
    ("拥抱", &["yong", "bao"], "🫂"),
    ("信用卡", &["xin", "yong", "ka"], "💳"),
    ("牛", &["niu"], "🐮"),
];
/// Full pinyin and one double-pinyin scheme (`1 = xiaohe`).
const SCHEMES: [(u32, &str); 2] = [(0, "quanpin"), (1, "xiaohe")];

struct Resources {
    dict: PathBuf,
    english: PathBuf,
    emoji: PathBuf,
    /// Keeps the staged package directory holding `english` alive.
    _package: tempfile::TempDir,
}

fn resources() -> Option<Resources> {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let out = data.join("out");
    let dict = out.join("base.lx");
    let english = out.join("english-words.tsv");
    let levels = data.join("levels").join(engine::english::LEVELS_FILE_NAME);
    let emoji = out.join("emoji-annotations.tsv");
    let missing: Vec<_> = [&dict, &english, &levels, &emoji]
        .into_iter()
        .filter(|path| !path.is_file())
        .map(|path| path.display().to_string())
        .collect();
    if missing.is_empty() {
        let package = tempfile::tempdir().unwrap();
        let staged = package.path().join("english-words.tsv");
        std::fs::copy(&english, &staged).unwrap();
        std::fs::copy(
            &levels,
            package.path().join(engine::english::LEVELS_FILE_NAME),
        )
        .unwrap();
        return Some(Resources {
            dict,
            english: staged,
            emoji,
            _package: package,
        });
    }
    let message = format!("real product resources absent: {}", missing.join(", "));
    assert!(
        std::env::var_os("LINGXI_REQUIRE_REAL_RESOURCES").is_none(),
        "{message}"
    );
    eprintln!("SKIP real_resources: {message}");
    None
}

fn bytes(text: &str) -> LxBytes {
    LxBytes {
        ptr: text.as_ptr(),
        len: text.len() as u32,
        _pad: 0,
    }
}

fn text(value: LxBytes) -> String {
    if value.len == 0 {
        return String::new();
    }
    String::from_utf8(unsafe { slice::from_raw_parts(value.ptr, value.len as usize) }.to_vec())
        .unwrap()
}

struct Host(*mut LxHost);

impl Host {
    fn new(res: &Resources, scheme: u32, english: bool, emoji: bool, learn: Option<&Path>) -> Self {
        Self::with_page_size(res, scheme, english, emoji, learn, 9)
    }

    fn with_page_size(
        res: &Resources,
        scheme: u32,
        english: bool,
        emoji: bool,
        learn: Option<&Path>,
        page_size: u32,
    ) -> Self {
        let dict = res.dict.to_str().unwrap();
        let english_path = res.english.to_str().unwrap();
        let emoji_path = res.emoji.to_str().unwrap();
        let learn_dir = learn.map_or("", |dir| dir.to_str().unwrap());
        let config = LxHostConfig {
            size: size_of::<LxHostConfig>() as u32,
            version: LX_HOST_CONFIG_VERSION,
            dict_path: bytes(dict),
            learn_dir: bytes(learn_dir),
            page_size,
            scheme,
            jianpin_enabled: 1,
            max_candidates: LX_MAX_CANDIDATES_LIMIT,
            fuzzy_mask: 0,
            reserved0: 0,
            reserved1: 0,
            english_path: bytes(english_path),
            emoji_path: bytes(emoji_path),
            english_candidates_enabled: u32::from(english),
            emoji_candidates_enabled: u32::from(emoji),
        };
        let mut host = ptr::null_mut();
        assert_eq!(unsafe { lx_host_create(&config, &mut host) }, LxStatus::Ok);
        Self(host)
    }

    fn process(&self, kind: u32, arg0: u64) -> LxFrame {
        let event = LxEvent {
            size: size_of::<LxEvent>() as u32,
            version: LX_ABI_VERSION,
            kind,
            flags: 0,
            now_ms: 0,
            arg0,
            arg1: 0,
        };
        let mut frame = ptr::null();
        assert_eq!(
            unsafe { lx_host_process(self.0, &event, &mut frame) },
            LxStatus::Ok
        );
        unsafe { *frame }
    }

    /// Types `keys` and returns the first page as `(text, kind, flags)`.
    fn type_keys(&self, keys: &str) -> Vec<(String, u32, u32)> {
        let frame = keys
            .bytes()
            .fold(None, |_, key| {
                Some(self.process(LX_EV_CHAR, u64::from(key)))
            })
            .unwrap();
        if frame.candidate_count == 0 {
            return Vec::new();
        }
        unsafe { slice::from_raw_parts(frame.candidates_ptr, frame.candidate_count as usize) }
            .iter()
            .map(|c| (text(c.text), c.kind, c.flags))
            .collect()
    }

    fn select(&self, index: usize) -> String {
        text(self.process(LX_EV_SELECT, index as u64).commit)
    }
}

impl Drop for Host {
    fn drop(&mut self) {
        // The host's panic guard installs a panic hook, which aborts while a failed assertion
        // is already unwinding; leak the handle then so the assertion message survives.
        if !std::thread::panicking() {
            unsafe { lx_host_destroy(self.0) };
        }
    }
}

fn keys(scheme: &str, syllables: &[&str]) -> String {
    if scheme == "quanpin" {
        return syllables.concat();
    }
    let table =
        DoublePinyinScheme::builtin(BuiltinDoublePinyin::from_name(scheme).unwrap()).unwrap();
    syllables
        .iter()
        .flat_map(|name| table.encode(syllable::syllable_id(name).unwrap()).unwrap())
        .map(char::from)
        .collect()
}

fn position(list: &[(String, u32, u32)], text: &str) -> Option<usize> {
    list.iter().position(|c| c.0 == text)
}

/// A Chinese L1 candidate: a lexical kind, no English flag, and Han text.
fn is_chinese(candidate: &(String, u32, u32)) -> bool {
    candidate.2 & LX_CAND_FLAG_ENGLISH == 0
        && [
            LX_CAND_KIND_SENTENCE,
            LX_CAND_KIND_WORD,
            LX_CAND_KIND_CHAR,
            LX_CAND_KIND_COMPLETION,
        ]
        .contains(&candidate.1)
        && candidate
            .0
            .chars()
            .any(|c| ('\u{4e00}'..='\u{9fff}').contains(&c))
}

/// English entries form one block that precedes every Chinese candidate on the page.
fn assert_english_block_precedes_chinese(list: &[(String, u32, u32)], context: &str) {
    let english = list
        .iter()
        .enumerate()
        .filter(|(_, c)| c.2 & LX_CAND_FLAG_ENGLISH != 0)
        .map(|(index, _)| index)
        .collect::<Vec<_>>();
    let last_english = *english
        .last()
        .unwrap_or_else(|| panic!("{context}: {list:?}"));
    let first_chinese = list.iter().position(is_chinese);
    assert!(
        first_chinese.is_none_or(|first| first > last_english),
        "{context}: English must precede other L1: {list:?}"
    );
}

fn emoji_count(list: &[(String, u32, u32)]) -> usize {
    list.iter().filter(|c| c.1 == LX_CAND_KIND_EMOJI).count()
}

/// Asserts `emoji` comes from the first L1 source and occupies the third slot without padding.
fn assert_third(list: &[(String, u32, u32)], source: &str, emoji: &str, context: &str) {
    let source_at = position(list, source).unwrap_or_else(|| panic!("{context}: {list:?}"));
    assert_eq!(source_at, 0, "{context}: {list:?}");
    let item = list
        .get(usize::min(2, list.len() - 1))
        .unwrap_or_else(|| panic!("{context}: {list:?}"));
    assert_eq!(
        (item.0.as_str(), item.1, item.2),
        (emoji, LX_CAND_KIND_EMOJI, 0),
        "{context}: {list:?}"
    );
    assert_eq!(emoji_count(list), 1, "{context}: {list:?}");
}

#[test]
fn chinese_sources_put_approved_emoji_third_in_both_schemes() {
    let Some(res) = resources() else { return };
    for (code, scheme) in SCHEMES {
        for (word, syllables, emoji) in CHINESE_EMOJI {
            let input = keys(scheme, syllables);
            let host = Host::new(&res, code, true, true, None);
            let list = host.type_keys(&input);
            let context = format!("{scheme} `{input}` for {word}");
            assert_eq!(list[0].0, *word, "{context}: {list:?}");
            assert_third(&list, word, emoji, &context);
            assert_eq!(
                host.select(position(&list, emoji).unwrap()),
                *emoji,
                "{context}"
            );
            let host = Host::new(&res, code, true, true, None);
            host.type_keys(&input);
            assert_eq!(host.select(0), *word, "{context}");
        }
    }
}

#[test]
fn ok_shows_display_english_then_emoji_and_commits_each() {
    let Some(res) = resources() else { return };
    for (code, scheme) in SCHEMES {
        let host = Host::new(&res, code, true, true, None);
        let list = host.type_keys("ok");
        let context = format!("{scheme} `ok`");
        let english: Vec<_> = list
            .iter()
            .filter(|candidate| candidate.2 & LX_CAND_FLAG_ENGLISH != 0)
            .map(|candidate| candidate.0.as_str())
            .collect();
        // The resource's canonical display spelling is `OK`; raw keys stay lowercase.
        assert_eq!(english, ["OK"], "{context}: {list:?}");
        assert_third(&list, "OK", "👌", &context);
        // Full pinyin has its usual Chinese candidates; xiaohe gets the approved
        // zero-Chinese double-pinyin fallback for this invalid pair.
        assert!(list.iter().any(is_chinese), "{context}: {list:?}");
        if scheme == "quanpin" {
            assert_english_block_precedes_chinese(&list, &context);
        }
        let english_at = position(&list, "OK").unwrap_or_else(|| panic!("{context}: {list:?}"));
        assert_eq!(host.select(english_at), "OK");
        let host = Host::new(&res, code, true, true, None);
        let list = host.type_keys("ok");
        let emoji_at = position(&list, "👌").unwrap_or_else(|| panic!("{context}: {list:?}"));
        assert_eq!(host.select(emoji_at), "👌");
    }
}

/// The approved product preference `applic → application` (not a frequency) puts
/// `application` first; the rest are CEFR-listed words by level, then length. Rare
/// dictionary words (`applicability`, `applicable`) never complete. At most 3 longer completions
/// appear when there is no exact English hit. Exact full-span Chinese remains first when
/// an English prefix is also present; ordinary abbreviation candidates remain in L1 order.
#[test]
fn applic_completions_coexist_with_chinese_and_commit_full_word() {
    let Some(res) = resources() else { return };
    for (code, scheme) in SCHEMES {
        let host = Host::new(&res, code, true, true, None);
        let list = host.type_keys("applic");
        let context = format!("{scheme} `applic`");
        let english: Vec<_> = list
            .iter()
            .filter(|c| c.2 & LX_CAND_FLAG_ENGLISH != 0)
            .map(|c| c.0.as_str())
            .collect();
        assert_eq!(english, ["application", "applicant"], "{context}: {list:?}");
        assert_eq!(list[0].0, "application", "{context}: {list:?}");
        // Full pinyin reads the prefix as Chinese; default-on neighbor correction
        // also gives xiaohe a valid Chinese prefix (for example ap -> ao).
        assert!(
            list.iter().any(is_chinese),
            "{context}: Chinese coexists: {list:?}"
        );
        assert_english_block_precedes_chinese(&list, &context);
        assert_eq!(host.select(0), "application", "{context}");

        let host = Host::new(&res, code, true, true, None);
        let list = host.type_keys("applicati");
        let at = position(&list, "application").unwrap_or_else(|| panic!("{scheme}: {list:?}"));
        assert_eq!(list[at].2, LX_CAND_FLAG_ENGLISH);
        assert_eq!(host.select(at), "application", "{scheme} `applicati`");
    }
}

/// Spec §5.2 example `applic → application、啊、阿…` in both schemes.
#[test]
fn applic_ranks_application_first_per_spec_example() {
    let Some(res) = resources() else { return };
    for (code, scheme) in SCHEMES {
        let host = Host::new(&res, code, true, true, None);
        let list = host.type_keys("applic");
        assert_eq!(
            list[0],
            ("application".to_owned(), 1, LX_CAND_FLAG_ENGLISH),
            "{scheme}: {list:?}"
        );
    }
}

#[test]
fn real_resource_unified_ranking_preserves_public_candidate_kinds() {
    let Some(res) = resources() else { return };
    // Candidate-kind coverage inspects the full configured window, independently
    // of whether new correction proofs move a partial word off the first page.
    let host = Host::with_page_size(&res, 0, false, false, None, 45);

    let shiyi = host.type_keys("shiyi");
    // 2026-11-05: the approved joint-score contract removes the old hard source/type
    // order. This ABI regression pins every named candidate's kind/flags, not that order.
    for text in ["是以", "十一", "事宜", "食邑"] {
        assert!(
            shiyi.contains(&(text.to_owned(), LX_CAND_KIND_WORD, 0)),
            "shiyi must retain the real word owner for {text}: {shiyi:?}"
        );
    }

    let zuheci = Host::with_page_size(&res, 0, false, false, None, 45).type_keys("zuheci");
    for (text, kind) in [
        ("组合此", LX_CAND_KIND_SENTENCE),
        ("组合次", LX_CAND_KIND_SENTENCE),
        ("组合茨", LX_CAND_KIND_SENTENCE),
        ("组合", LX_CAND_KIND_WORD),
        ("组", LX_CAND_KIND_CHAR),
    ] {
        assert!(
            zuheci.contains(&(text.to_owned(), kind, 0)),
            "zuheci must retain the public kind for {text}: {zuheci:?}"
        );
    }
}

#[test]
fn four_toggle_combinations_remove_only_their_own_family() {
    let Some(res) = resources() else { return };
    for (code, scheme) in SCHEMES {
        let haha = keys(scheme, &["ha", "ha"]);
        for (english, emoji) in [(true, true), (true, false), (false, true), (false, false)] {
            let context = format!("{scheme} english={english} emoji={emoji}");
            let host = Host::new(&res, code, english, emoji, None);
            let ok = host.type_keys("ok");
            let has_english = ok.iter().any(|c| c.2 & LX_CAND_FLAG_ENGLISH != 0);
            assert_eq!(has_english, english, "{context} `ok`: {ok:?}");
            // `ok → 👌` needs both the English source and emoji enabled.
            assert_eq!(
                position(&ok, "👌").is_some(),
                english && emoji,
                "{context} `ok`: {ok:?}"
            );
            assert!(!ok.is_empty(), "{context} `ok`: raw input stays selectable");
            if scheme == "quanpin" {
                assert!(
                    ok.iter().any(is_chinese),
                    "{context} `ok`: Chinese unaffected: {ok:?}"
                );
            }

            let host = Host::new(&res, code, english, emoji, None);
            let chinese = host.type_keys(&haha);
            assert_eq!(chinese[0].0, "哈哈", "{context}: {chinese:?}");
            assert_eq!(
                position(&chinese, "😄").is_some(),
                emoji,
                "{context}: Chinese emoji follows only the emoji toggle: {chinese:?}"
            );
        }
    }
}

#[test]
fn learning_store_gains_no_english_or_emoji_words_or_ngrams() {
    let Some(res) = resources() else { return };
    for (code, scheme) in SCHEMES {
        let learn = tempfile::tempdir().unwrap();
        let host = Host::new(&res, code, true, true, Some(learn.path()));
        let haha = keys(scheme, &["ha", "ha"]);
        let gaoxing = keys(scheme, &["gao", "xing"]);
        // Chinese word, Chinese emoji, English exact, English emoji, English completion, then
        // Chinese again so any leaked English/emoji context would form an n-gram.
        let steps: [(&str, &str); 6] = [
            (&haha, "哈哈"),
            (&haha, "😄"),
            ("ok", "OK"),
            ("ok", "👌"),
            ("applicati", "application"),
            (&gaoxing, "高兴"),
        ];
        for (input, pick) in steps {
            let list = host.type_keys(input);
            let at = position(&list, pick).unwrap_or_else(|| panic!("{scheme} {pick}: {list:?}"));
            assert_eq!(host.select(at), pick);
        }
        assert_eq!(unsafe { lx_host_persist(host.0) }, LxStatus::Ok);
        drop(host);

        let stored: String = ["words.tsv", "counts.tsv", "ngram.tsv"]
            .iter()
            .map(|name| read_table(learn.path(), name))
            .collect();
        assert!(
            stored.contains("哈哈"),
            "{scheme}: Chinese is learned: {stored}"
        );
        for forbidden in ["OK", "ok", "application", "applic", "😄", "👌"] {
            assert!(
                !stored.contains(forbidden),
                "{scheme}: learning store contains `{forbidden}`:\n{stored}"
            );
        }
        // English and emoji commits break Chinese context: no `哈哈 → 高兴` bigram bridges them.
        assert!(
            !has_bigram(&learn, "哈哈", "高兴"),
            "{scheme}: n-gram bridged across English/emoji:\n{stored}"
        );
    }
}

/// Regression: a confirmed Chinese commit turns that word into a learned personal expression.
/// Its canonical dictionary twin must stay on the first page together with the emoji that
/// follows it, so the alias cannot hide the twin behind the single character candidates.
#[test]
fn confirmed_chinese_commit_keeps_the_twin_and_its_emoji_on_the_first_page() {
    let Some(res) = resources() else { return };
    for (code, scheme) in SCHEMES {
        let learn = tempfile::tempdir().unwrap();
        let host = Host::new(&res, code, true, true, Some(learn.path()));
        let haha = keys(scheme, &["ha", "ha"]);
        let first = host.type_keys(&haha);
        let at = position(&first, "哈哈").unwrap_or_else(|| panic!("{scheme} 哈哈: {first:?}"));
        assert_eq!(host.select(at), "哈哈");

        let again = host.type_keys(&haha);
        let at = position(&again, "哈哈").unwrap_or_else(|| panic!("{scheme} 哈哈: {again:?}"));
        assert_eq!(at, 0, "{scheme}: the committed word stays first: {again:?}");
        let emoji_at = position(&again, "😄").unwrap_or_else(|| panic!("{scheme} 😄: {again:?}"));
        assert_eq!(
            emoji_at, 2,
            "{scheme}: the emoji occupies the third slot: {again:?}"
        );
        assert_eq!(host.select(emoji_at), "😄");
    }
}

/// Control for the bridge assertion: adjacent Chinese commits do form the bigram, so its
/// absence above is caused by the English/emoji commits rather than by learning being off.
#[test]
fn adjacent_chinese_commits_do_form_the_bigram() {
    let Some(res) = resources() else { return };
    for (code, scheme) in SCHEMES {
        let learn = tempfile::tempdir().unwrap();
        let host = Host::new(&res, code, true, true, Some(learn.path()));
        for (syllables, pick) in [(&["ha", "ha"], "哈哈"), (&["gao", "xing"], "高兴")] {
            let list = host.type_keys(&keys(scheme, syllables));
            let at = position(&list, pick).unwrap_or_else(|| panic!("{scheme} {pick}: {list:?}"));
            assert_eq!(host.select(at), pick);
        }
        assert_eq!(unsafe { lx_host_persist(host.0) }, LxStatus::Ok);
        drop(host);
        assert!(has_bigram(&learn, "哈哈", "高兴"), "{scheme}");
    }
}

fn has_bigram(learn: &tempfile::TempDir, left: &str, right: &str) -> bool {
    read_table(learn.path(), "ngram.tsv")
        .lines()
        .any(|line| line.split('\t').take(2).eq([left, right]))
}

#[test]
fn high_frequency_words_rank_correctly_with_full_dictionary() {
    let Some(_res) = resources() else { return };
    // Regression test: when base.lx (51M) is accidentally replaced with seed.lx (6.5M),
    // high-frequency words like "防御" (fangyu), "原因" (yuanyin), "这是" (zheshi)
    // disappear or drop in ranking, breaking pinyin segmentation.
    //
    // This test ensures the full dictionary is present and high-frequency words
    // rank within the first page (page_size = 9) as complete sentences or compounds.
    for (code, scheme_name) in SCHEMES {
        let res = resources().unwrap();
        let host = Host::new(&res, code, true, true, None);

        // Test case: "fangyu" should surface candidates containing "防御" in first page.
        let list = host.type_keys(&keys(scheme_name, &["fang", "yu"]));
        let has_fangyu = list.iter().take(9).any(|c| c.0.contains("防御"));
        assert!(
            has_fangyu,
            "{scheme_name} fangyu: no candidate containing \"防御\" in first page. list: {list:?}"
        );

        // Test case: "yuanyin" should surface candidates containing "原因" in first page.
        let list = host.type_keys(&keys(scheme_name, &["yuan", "yin"]));
        let has_yuanyin = list.iter().take(9).any(|c| c.0.contains("原因"));
        assert!(
            has_yuanyin,
            "{scheme_name} yuanyin: no candidate containing \"原因\" in first page. list: {list:?}"
        );

        // Test case: "zheshi" should surface candidates containing "这是" in first page.
        let list = host.type_keys(&keys(scheme_name, &["zhe", "shi"]));
        let has_zheshi = list.iter().take(9).any(|c| c.0.contains("这是"));
        assert!(
            has_zheshi,
            "{scheme_name} zheshi: no candidate containing \"这是\" in first page. list: {list:?}"
        );
    }
}
