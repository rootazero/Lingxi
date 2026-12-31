//! Dictionary accuracy replay through the public host ABI, with AI disabled.
#![allow(clippy::unwrap_used, clippy::expect_used)]

#[path = "dictionary_accuracy/ablation.rs"]
mod ablation;
mod ai_host_support;

use std::path::Path;
use std::ptr;
use std::time::Instant;

use ffi::abi::{LX_EV_BACKSPACE, LxEvent, LxStatus};
use ffi::host::{lx_host_create_with_domain, lx_host_persist, lx_host_set_learning_enabled};
use pinyin::{BuiltinDoublePinyin, DoublePinyinScheme, syllable};
use serde_json::json;

use ai_host_support::*;

const PAGE_SIZE: u32 = 3;
const PHRASE: &str = "dao shi wo tong zhi ni";
const ARCHIVE_CASES: [(&str, &str, &str); 5] = [
    ("name", "fu ni qi shou gao", "伏尼契手稿"),
    ("time", PHRASE, "到时我通知你"),
    ("contrast", PHRASE, "倒是我通知你"),
    ("mentor", "dao shi", "导师"),
    ("taoist", "dao shi", "道士"),
];

#[test]
fn all_pages_include_tail() {
    let tsv = (0..97u32)
        .map(|i| {
            format!(
                "{}\ta\t{}\n",
                char::from_u32(0x4e00 + i).unwrap(),
                10000 - i
            )
        })
        .collect::<String>();
    let host = HostHandle::with_dict(&tsv);
    let pages = host.all_pages(host.replay(&char_event(b'a')));
    let visited: usize = pages.iter().map(|page| page.candidates.len()).sum();
    assert!(visited > 64);
    assert_eq!(visited, 97);
    let tail = pages.last().unwrap();
    assert!(!tail.more);
    assert!(host.replay(&noop_refresh()) == *tail);
    let selected = host.replay(&select_event(visited as u32 - 1));
    assert_eq!(&selected.commit, &tail.candidates.last().unwrap().text);
}

struct Archive<'a> {
    root: &'a Path,
    domain: bool,
    scheme: usize,
}

impl Archive<'_> {
    fn open(&self, learning: Option<&Path>) -> HostHandle {
        let base = self.root.join("base.lx");
        let domain = self.root.join("domain.lx");
        let mut cfg = config(&base);
        cfg.page_size = PAGE_SIZE;
        cfg.scheme = self.scheme as u32;
        if let Some(dir) = learning {
            cfg.learn_dir = lx_bytes(dir.to_str().unwrap());
        }
        let extension = if self.domain {
            lx_bytes(domain.to_str().unwrap())
        } else {
            empty_bytes()
        };
        let mut host = ptr::null_mut();
        // SAFETY: the path buffers and out pointer outlive this synchronous call.
        assert_eq!(
            unsafe { lx_host_create_with_domain(&cfg, extension, &mut host) },
            LxStatus::Ok
        );
        assert!(!host.is_null());
        HostHandle(host)
    }

    fn keys(&self, reading: &str) -> Vec<u8> {
        if self.scheme == 0 {
            return reading.replace(' ', "").into_bytes();
        }
        let table = DoublePinyinScheme::builtin(BuiltinDoublePinyin::ALL[self.scheme - 1]).unwrap();
        reading
            .split_whitespace()
            .flat_map(|s| table.encode(syllable::syllable_id(s).unwrap()).unwrap())
            .collect()
    }
}

fn position(pages: &[ReplayPage], target: &str) -> Option<u32> {
    pages.iter().find_map(|page| {
        page.candidates
            .iter()
            .position(|item| item.text == target)
            .map(|i| page.start + i as u32)
    })
}

/// Replay only the fixed test inputs. Logs contain positions and equality checks,
/// never the dictionary window or the host's committed bytes.
fn observe(
    archive: &Archive,
    host: &HostHandle,
    case: &str,
    mode: &str,
    reading: &str,
    target: &str,
    cold: &[ReplayPage],
) -> Vec<ReplayPage> {
    let keys = archive.keys(reading);
    let mut trace = Vec::new();
    let mut frames = Vec::new();
    for (i, key) in keys.iter().enumerate() {
        let started = Instant::now();
        let frame = track_a(host.0, &char_event(*key));
        let ns = started.elapsed().as_nanos();
        // SAFETY: no host call between track_a and reading this frame.
        let page = unsafe { ReplayPage::copy_from(frame) };
        trace.push(json!({
            "key": i + 1, "ns": ns, "start": page.start, "count": page.candidates.len(),
            "rank_on_page": page.candidates.iter().position(|s| s.text == target).map(|p| p + 1),
        }));
        frames.push(page);
    }
    // The two first windows can match even if a later page has changed.
    let initial_pages = host.all_pages(frames.last().unwrap().clone());
    let initial_rank = position(&initial_pages, target).map(|i| i + 1);
    let back = host.replay(&LxEvent {
        kind: LX_EV_BACKSPACE,
        ..noop_refresh()
    });
    let retyped = host.replay(&char_event(*keys.last().unwrap()));
    let pages = host.all_pages(retyped);
    let retype_matches = pages == initial_pages;
    let index = position(&pages, target);
    let retyped_rank = index.map(|i| i + 1);
    // Also record the actual top selection when the requested text is absent.
    let selected = index.or_else(|| (!pages[0].candidates.is_empty()).then_some(0));
    let commit = selected.map(|i| host.replay(&select_event(i)).commit);
    let commit_match = index.map(|_| commit.as_deref() == Some(target));
    let first_difference = frames
        .iter()
        .zip(cold)
        .position(|(a, b)| a.candidates != b.candidates)
        .map(|i| i + 1);
    let scheme = if archive.scheme == 0 {
        "quanpin"
    } else {
        BuiltinDoublePinyin::ALL[archive.scheme - 1].canonical_name()
    };
    println!(
        "ACCURACY {}",
        json!({
            "case": case, "mode": mode, "scheme": scheme, "dictionary": if archive.domain {"base+domain"} else {"base"},
            "keys": trace, "first_difference": first_difference, "backspace_matches": back == frames[frames.len()-2],
            "retype_matches": retype_matches, "page_starts": pages.iter().map(|p| p.start).collect::<Vec<_>>(),
            "initial_rank": initial_rank, "retyped_rank": retyped_rank,
            "visited": pages.iter().map(|p| p.candidates.len()).sum::<usize>(), "rank": retyped_rank,
            "page": index.map(|i| i / PAGE_SIZE + 1), "selected_rank": selected.map(|i| i+1),
            "committed": commit.is_some_and(|text| !text.is_empty()), "commit_match": commit_match,
        })
    );
    check_backspace(&back, &frames[frames.len() - 2], case, mode, keys.len());
    assert!(
        retype_matches,
        "retype case={case} mode={mode} initial={initial_rank:?} retyped={retyped_rank:?}"
    );
    assert_ne!(
        commit_match,
        Some(false),
        "absolute selection did not commit the target"
    );
    frames
}

fn check_backspace(actual: &ReplayPage, expected: &ReplayPage, case: &str, mode: &str, key: usize) {
    assert!(
        actual == expected,
        "backspace case={case} mode={mode} key={key}"
    );
}

fn check_setup_commit(actual: &str, expected: &str, index: u32) {
    assert!(actual == expected, "setup commit index={index}");
}

#[test]
fn archive_failure_messages_exclude_candidate_and_commit_text() {
    let page = |marker: &str| ReplayPage {
        start: 0,
        candidates: vec![ReplayCandidate {
            text: marker.into(),
            ..Default::default()
        }],
        more: false,
        commit: marker.into(),
    };
    let actual = page("PRIVATE_ACTUAL");
    let expected = page("PRIVATE_EXPECTED");
    let failures = [
        std::panic::catch_unwind(|| check_backspace(&actual, &expected, "fixture", "cold", 2)),
        std::panic::catch_unwind(|| check_setup_commit(&actual.commit, &expected.commit, 7)),
    ];
    for failure in failures {
        let message = failure.unwrap_err().downcast::<String>().unwrap();
        assert!(!message.contains("PRIVATE_"), "failure exposed replay text");
    }
}

fn first_page(host: &HostHandle, keys: &[u8]) -> ReplayPage {
    let frame = type_keys(host.0, keys);
    // SAFETY: the frame still belongs to the live host and no event intervened.
    unsafe { ReplayPage::copy_from(frame) }
}

fn setup_index(host: &HostHandle, keys: &[u8], target: &str) -> u32 {
    let pages = host.all_pages(first_page(host, keys));
    position(&pages, target).expect("missing setup candidate")
}

// Keep the original baseline: Select without an action intent is passive.
fn prime(host: &HostHandle, keys: &[u8], target: &str) {
    let index = setup_index(host, keys, target);
    check_setup_commit(&host.replay(&select_event(index)).commit, target, index);
}

fn learn_once(host: &HostHandle, keys: &[u8], selection: &str) {
    // SAFETY: the host and isolated learning directory are alive.
    assert_eq!(
        unsafe { lx_host_set_learning_enabled(host.0, 1) },
        LxStatus::Ok
    );
    prime(host, keys, selection);
    save_learning(host);
}

#[test]
#[ignore = "requires explicit LINGXI_ACCURACY_DICT with base.lx and domain.lx"]
fn archived_dictionary_replay() {
    let root = archive_path();
    let root = root.as_path();
    for file in ["base.lx", "domain.lx"] {
        assert!(root.join(file).is_file(), "missing {file}");
    }
    for domain in [false, true] {
        for scheme in 0..=BuiltinDoublePinyin::ALL.len() {
            let archive = Archive {
                root,
                domain,
                scheme,
            };
            for (case, reading, target) in ARCHIVE_CASES {
                let cold = observe(
                    &archive,
                    &archive.open(None),
                    case,
                    "cold",
                    reading,
                    target,
                    &[],
                );
                if scheme != 0 {
                    continue;
                }
                let seeds: &[(&str, &str, &str)] = match case {
                    "name" => &[("local", "qi shou", "起手")],
                    "time" => &[
                        ("you", "ni", "你"),
                        ("notify", "tong zhi", "通知"),
                        ("same_reading", PHRASE, "倒是我通知你"),
                    ],
                    _ => &[],
                };
                for (seed, prefix, selection) in seeds {
                    let keys = archive.keys(prefix);
                    let dir = tempfile::tempdir().unwrap();
                    for mode in ["context", "learn_context", "reopen"] {
                        let host = archive.open((mode != "context").then_some(dir.path()));
                        match mode {
                            "context" => prime(&host, &keys, selection),
                            "learn_context" => learn_once(&host, &keys, selection),
                            _ => (),
                        }
                        observe(
                            &archive,
                            &host,
                            case,
                            &format!("{seed}_{mode}"),
                            reading,
                            target,
                            &cold,
                        );
                    }
                }
            }
        }
    }
}

fn archive_path() -> std::path::PathBuf {
    std::env::var_os("LINGXI_ACCURACY_DICT")
        .filter(|value| !value.is_empty())
        .expect("set LINGXI_ACCURACY_DICT to a verified archive")
        .into()
}

fn join_pages(archive: &Archive, prefix: &str, selection: &str, reading: &str) -> Vec<ReplayPage> {
    let host = archive.open(None);
    if !prefix.is_empty() {
        prime(&host, &archive.keys(prefix), selection);
    }
    replay_pages(archive, &host, reading)
}

fn replay_pages(archive: &Archive, host: &HostHandle, reading: &str) -> Vec<ReplayPage> {
    let keys = archive.keys(reading);
    let mut frames = keys
        .iter()
        .map(|&key| host.replay(&char_event(key)))
        .collect::<Vec<_>>();
    let pages = host.all_pages(frames.pop().unwrap());
    let back = host.replay(&LxEvent {
        kind: LX_EV_BACKSPACE,
        ..noop_refresh()
    });
    assert!(frames.pop().is_some_and(|previous| previous == back));
    let retyped = host.all_pages(host.replay(&char_event(*keys.last().unwrap())));
    assert!(pages == retyped);
    for previous in pages.iter().rev().skip(1) {
        let returned = host.replay(&LxEvent {
            kind: ffi::abi::LX_EV_MOVE_PAGE,
            arg1: (-1_i64) as u64,
            ..noop_refresh()
        });
        assert!(
            returned == *previous,
            "return page start={}",
            previous.start
        );
    }
    pages
}

fn assert_same_order(cold: &[ReplayPage], after: &[ReplayPage], mode: &str) {
    for (before, current) in cold.iter().zip(after) {
        assert_eq!(current.start, before.start, "{mode}");
        let (after, cold) = (&current.candidates, &before.candidates);
        if after != cold {
            let offset = after.iter().zip(cold).take_while(|(a, b)| a == b).count();
            eprintln!(
                "{mode} first difference at index {}",
                before.start as usize + offset
            );
        }
        assert_eq!(after, cold);
        assert_eq!(current.more, before.more, "{mode}");
    }
    assert_eq!(after.len(), cold.len(), "{mode}");
}

#[test]
#[ignore = "requires explicit LINGXI_ACCURACY_DICT with base.lx and domain.lx"]
fn stable_archive_order() {
    let root = archive_path();
    for domain in [false, true] {
        let archive = Archive {
            root: &root,
            domain,
            scheme: 0,
        };
        let pages = join_pages(&archive, "", "", PHRASE);
        let cold = &pages[0].candidates;
        assert_eq!(cold[0].text, "到时我通知你");
        let empty = tempfile::tempdir().unwrap();
        let host = archive.open(Some(empty.path()));
        assert_same_order(&pages, &replay_pages(&archive, &host, PHRASE), "empty");
        for (prefix, selection) in [("ni", "你"), ("tong zhi", "通知")] {
            let after = join_pages(&archive, prefix, selection, PHRASE);
            assert_same_order(&pages, &after, prefix);
        }
        let pending = tempfile::tempdir().unwrap();
        let host = archive.open(Some(pending.path()));
        explicit_pick(&host, &archive.keys(PHRASE), "倒是我通知你");
        save_learning(&host);
        assert_same_order(&pages, &replay_pages(&archive, &host, PHRASE), "one vote");
        let reopened = archive.open(Some(pending.path()));
        assert_same_order(&pages, &replay_pages(&archive, &reopened, PHRASE), "reopen");
        let name = "fu ni qi shou gao";
        let cold = join_pages(&archive, "", "", name);
        let local = restored_qishou();
        let host = archive.open(Some(local.path()));
        assert_same_order(&cold, &replay_pages(&archive, &host, name), "expression");
    }
}

#[cfg(feature = "join-competition")]
#[test]
#[ignore = "requires explicit LINGXI_ACCURACY_DICT with base.lx and domain.lx"]
fn long_sentence_survives_prefix_join() {
    let root = archive_path();
    for domain in [false, true] {
        for scheme in 0..=BuiltinDoublePinyin::ALL.len() {
            let archive = Archive {
                root: &root,
                domain,
                scheme,
            };
            for (prefix, selection) in [("", ""), ("tong zhi", "通知"), ("ni", "你")] {
                let pages = join_pages(&archive, prefix, selection, "dao shi wo tong zhi ni");
                let time = position(&pages, "到时我通知你");
                let contrast = position(&pages, "倒是我通知你");
                println!("JOIN {domain} {scheme} {prefix:?} time={time:?} contrast={contrast:?}");
                assert!(
                    time.is_some(),
                    "missing time domain={domain} scheme={scheme} prefix={prefix}"
                );
                assert!(
                    contrast.is_some(),
                    "missing contrast domain={domain} scheme={scheme} prefix={prefix}"
                );
                for target in ["到时我通知你", "倒是我通知你"] {
                    let count = pages
                        .iter()
                        .flat_map(|page| &page.candidates)
                        .filter(|item| item.text == target)
                        .count();
                    assert_eq!(count, 1, "domain={domain} scheme={scheme} prefix={prefix}");
                }
                assert_eq!((time, contrast), (Some(0), Some(1)));
            }
        }
    }
}

#[test]
#[ignore = "requires explicit LINGXI_ACCURACY_DICT with base.lx and domain.lx"]
fn short_join_remains_first_for_a_locked_prefix_only() {
    let root = archive_path();
    for domain in [false, true] {
        let archive = Archive {
            root: &root,
            domain,
            scheme: 0,
        };
        for (prefix, selection, tail, expected) in [
            ("you kong", "有空", "ma", "吗"),
            ("bei", "北", "jing", "京"),
            ("qing", "请", "wen", "问"),
            ("zhong", "中", "guo", "国"),
            ("ming", "明", "tian", "天"),
            ("shu", "输", "ru fa", "入法"),
            ("ling", "灵", "xi", "犀"),
            ("wo", "我", "men", "们"),
            ("shou", "手", "gao", "稿"),
            ("ni", "你", "hao", "好"),
            ("yin", "银", "hang", "行"),
            ("zai", "再", "jian", "见"),
            ("ni", "你", "dao shi", "倒是"),
        ] {
            let cold = join_pages(&archive, "", "", tail);
            let independent = join_pages(&archive, prefix, selection, tail);
            assert_same_order(&cold, &independent, prefix);
            let host = archive.open(None);
            let keys = archive.keys(&format!("{prefix} {tail}"));
            let at = setup_index(&host, &keys, selection);
            let locked = host.replay(&select_event(at));
            assert!(locked.commit.is_empty());
            let pages = host.all_pages(locked);
            assert_eq!(
                position(&pages, expected),
                Some(0),
                "domain={domain} prefix={prefix}"
            );
        }
    }
}

fn learning_rows(dir: &Path) -> learning::tsv::Rows {
    let (rows, report) = learning::tsv::read::load(dir);
    assert_eq!(report, learning::LoadReport::default());
    rows
}

fn explicit_selection(host: &HostHandle, index: u32) -> ReplayPage {
    let mut frame = ptr::null();
    // SAFETY: host, event and frame pointer are live for this synchronous call.
    let status = unsafe {
        ffi::host::lx_host_process_with_selection_intent(
            host.0,
            &select_event(index),
            ffi::LX_SELECTION_INTENT_EXPLICIT,
            &mut frame,
        )
    };
    assert_eq!(status, LxStatus::Ok);
    assert!(!frame.is_null());
    // SAFETY: the successful call published this frame and no host call intervened.
    unsafe { ReplayPage::copy_from(frame) }
}

fn explicit_pick(host: &HostHandle, keys: &[u8], selection: &str) {
    let index = setup_index(host, keys, selection);
    check_setup_commit(&explicit_selection(host, index).commit, selection, index);
}

fn save_learning(host: &HostHandle) {
    // SAFETY: the host owns an isolated, live learning directory.
    assert_eq!(unsafe { lx_host_persist(host.0) }, LxStatus::Ok);
}

fn reading_ids(reading: &str) -> Vec<u16> {
    reading
        .split_whitespace()
        .map(|s| syllable::syllable_id(s).unwrap())
        .collect()
}

#[test]
#[ignore = "requires explicit LINGXI_ACCURACY_DICT with base.lx and domain.lx"]
fn explicit_full_reading_survives_reopen_across_schemes() {
    use learning::preferences::PreferenceRole;
    let root = archive_path();
    let reading = "dao shi wo tong zhi ni";
    let syllables = reading_ids(reading);
    let choice = "倒是我通知你";
    for domain in [false, true] {
        let mut archive = Archive {
            root: &root,
            domain,
            scheme: 0,
        };
        let dir = tempfile::tempdir().unwrap();
        for role in [PreferenceRole::Pending, PreferenceRole::Established] {
            let host = archive.open(Some(dir.path()));
            explicit_pick(&host, &archive.keys(reading), choice);
            save_learning(&host);
            let rows = learning_rows(dir.path());
            assert_eq!(rows.preferences.len(), 1);
            let vote = &rows.preferences[0];
            assert_eq!(vote.role, role);
            assert!(vote.text == choice && vote.syllables == syllables);
        }
        // A later local choice sharing a prefix must not overwrite the whole preference.
        let host = archive.open(Some(dir.path()));
        explicit_pick(&host, &archive.keys("dao shi"), "到时");
        save_learning(&host);
        drop(host);
        let rows = learning_rows(dir.path());
        let established = rows.preferences.iter().any(|vote| {
            vote.syllables == syllables
                && vote.text == choice
                && vote.role == PreferenceRole::Established
        });
        assert!(established, "full preference lost, domain={domain}");
        for scheme in 0..=BuiltinDoublePinyin::ALL.len() {
            archive.scheme = scheme;
            let host = archive.open(Some(dir.path()));
            let pages = observe(
                &archive,
                &host,
                "contrast",
                "explicit_reopen",
                reading,
                choice,
                &[],
            );
            assert!(
                pages.last().unwrap().candidates[0].text == choice,
                "scheme={scheme}"
            );
        }
    }
}

fn observe_name(
    archive: &Archive,
    host: &HostHandle,
    mode: &str,
    cold: &[ReplayPage],
) -> Vec<ReplayPage> {
    observe(
        archive,
        host,
        "name",
        mode,
        "fu ni qi shou gao",
        "伏尼契手稿",
        cold,
    )
}

#[test]
#[ignore = "requires explicit LINGXI_ACCURACY_DICT with base.lx and domain.lx"]
fn archived_local_learning_replay() {
    let root = archive_path();
    for domain in [false, true] {
        let archive = Archive {
            root: &root,
            domain,
            scheme: 0,
        };
        let cold = observe_name(&archive, &archive.open(None), "cold", &[]);
        let replay = |host: &HostHandle, mode: &str| observe_name(&archive, host, mode, &cold);
        let keys = archive.keys("qi shou");
        let context = archive.open(None);
        explicit_pick(&context, &keys, "起手");
        replay(&context, "context_only");
        let passive = tempfile::tempdir().unwrap();
        let host = archive.open(Some(passive.path()));
        let first = first_page(&host, &keys);
        check_setup_commit(
            &host.replay(&space_event()).commit,
            &first.candidates[0].text,
            0,
        );
        save_learning(&host);
        let accepted = learning_rows(passive.path());
        assert!(accepted.preferences.is_empty());
        assert_eq!(accepted.tick, 1);
        replay(&host, "default_space");
        let dir = tempfile::tempdir().unwrap();
        let host = archive.open(Some(dir.path()));
        explicit_pick(&host, &keys, "起手");
        save_learning(&host);
        let rows = learning_rows(dir.path());
        assert_eq!(rows.preferences.len(), 1);
        let local = &rows.preferences[0];
        assert_eq!(local.role, learning::preferences::PreferenceRole::Pending);
        assert_eq!(local.count, 1);
        assert!(local.syllables == reading_ids("qi shou") && local.text == "起手");
        replay(&host, "explicit_context");
        drop(host);
        assert!(
            learning_rows(dir.path()) == rows,
            "replay changed the saved seed"
        );
        replay(&archive.open(Some(dir.path())), "explicit_reopen");
        trace_local_score(&archive, dir.path(), "explicit_reopen");
        isolate_local_learning(&rows, &archive, &cold);
    }
}

// Restore the historical control explicitly. A single ordinary pick no longer creates it.
fn restored_qishou() -> tempfile::TempDir {
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("expressions-v1.tsv"),
        "# learning v1 tick=1\nqi shou\t起手\t1\t1\n",
    )
    .unwrap();
    let rows = learning_rows(dir.path());
    assert_eq!(rows.expressions.len(), 1);
    assert_eq!(rows.expressions[0].syllables, reading_ids("qi shou"));
    assert!(rows.counts.is_empty() && rows.ngrams.is_empty() && rows.preferences.is_empty());
    dir
}

fn isolate_local_learning(rows: &learning::tsv::Rows, archive: &Archive, cold: &[ReplayPage]) {
    use learning::tsv::{Rows, generation::persist};
    assert_eq!(rows.counts.len(), 1);
    assert_eq!(rows.ngrams.len(), 1);
    assert!(rows.expressions.is_empty());
    assert!(rows.words.is_empty());
    // Keep each table's timestamps and the original commit tick. No votes are copied.
    for mode in ["counts", "ngram", "expression"] {
        let dir = if mode == "expression" {
            restored_qishou()
        } else {
            let mut isolated = Rows {
                tick: rows.tick,
                day: rows.day,
                ..Rows::default()
            };
            if mode == "counts" {
                isolated.dated_counts.clone_from(&rows.dated_counts);
            } else {
                isolated.dated_ngrams.clone_from(&rows.dated_ngrams);
            }
            let dir = tempfile::tempdir().unwrap();
            assert_eq!(persist(dir.path(), &isolated).unwrap(), 0);
            dir
        };
        let loaded = learning_rows(dir.path());
        assert_eq!(
            loaded.counts.len() + loaded.ngrams.len() + loaded.expressions.len(),
            1
        );
        let host = archive.open(Some(dir.path()));
        let frames = observe_name(archive, &host, mode, cold);
        trace_local_score(archive, dir.path(), mode);
        let head_changed =
            frames.last().unwrap().candidates[0] != cold.last().unwrap().candidates[0];
        println!(
            "LEARNING mode={mode} domain={} head_changed={head_changed}",
            archive.domain
        );
        assert!(!head_changed, "unexpected local lift from {mode}");
    }
}

// Report the winning path separately from the host result. A future improvement may
// remove this arc from the winner, so no assertion requires today's incorrect head.
fn trace_local_score(archive: &Archive, dir: &Path, mode: &str) {
    use engine::{Base, Engine, EngineConfig, InputScheme, KeyEvent, Learner};
    use learning::{FileLearner, LearnerConfig};
    let learner = FileLearner::open(dir, LearnerConfig::default());
    assert_eq!(learner.load_report(), &learning::LoadReport::default());
    let heat = learner.weight("起手");
    let domain = archive.root.join("domain.lx");
    let base = Base::open_with_domain(
        &archive.root.join("base.lx"),
        archive.domain.then_some(&domain),
    )
    .unwrap();
    let mut engine =
        Engine::new(base, EngineConfig::new(InputScheme::QuanPin)).with_learner(Box::new(learner));
    for key in archive.keys("fu ni qi shou gao") {
        engine.handle(KeyEvent::Char(key));
    }
    let path = engine.explain().chosen;
    let local = path
        .iter()
        .find(|a| a.text == "起手")
        .map(|a| (a.key_range, a.unigram, a.transition));
    let total = path.last().unwrap().total;
    println!(
        "LEARNING mode={mode} domain={} heat={heat} local={local:?} total={total}",
        archive.domain
    );
}

#[test]
#[ignore = "requires explicit LINGXI_ACCURACY_DICT with base.lx and domain.lx"]
fn archived_segmented_choices_commit_the_whole_input() {
    let root = archive_path();
    for domain in [false, true] {
        let archive = Archive {
            root: &root,
            domain,
            scheme: 0,
        };
        for (reading, parts) in [
            ("fu ni qi shou gao", &["伏", "尼", "契", "手稿"][..]),
            ("dao shi wo tong zhi ni", &["倒", "时", "我通知你"][..]),
        ] {
            let dir = tempfile::tempdir().unwrap();
            let host = archive.open(Some(dir.path()));
            let mut page =
                explicit_selection(&host, setup_index(&host, &archive.keys(reading), parts[0]));
            for part in &parts[1..] {
                assert!(page.commit.is_empty());
                let index = position(&host.all_pages(page), part).expect("missing segment");
                page = explicit_selection(&host, index);
            }
            assert!(page.commit == parts.concat());
            save_learning(&host);
            let rows = learning_rows(dir.path());
            assert!(
                rows.expressions
                    .iter()
                    .any(|e| e.text == page.commit && e.syllables == reading_ids(reading))
            );
        }
    }
}

#[test]
#[ignore = "requires explicit LINGXI_ACCURACY_DICT with base.lx and domain.lx"]
fn passive_sentence_preserves_every_partial_and_complete_page() {
    let root = archive_path();
    for domain in [false, true] {
        let archive = Archive {
            root: &root,
            domain,
            scheme: 0,
        };
        for reading in ["daoshiwotongzhin", "daoshiwotongzhini"] {
            let cold = join_pages(&archive, "", "", reading);
            let dir = tempfile::tempdir().unwrap();
            let host = archive.open(Some(dir.path()));
            learn_once(&host, &archive.keys(PHRASE), "倒是我通知你");
            let current = replay_pages(&archive, &host, reading);
            assert_same_order(&cold, &current, "same_reading_learn_context");
            drop(host);
            let reopened = archive.open(Some(dir.path()));
            let saved = replay_pages(&archive, &reopened, reading);
            assert_same_order(&cold, &saved, "same_reading_reopen");
        }
    }
}
