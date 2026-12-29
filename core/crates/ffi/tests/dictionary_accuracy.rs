//! Dictionary accuracy replay through the public host ABI, with AI disabled.
#![allow(clippy::unwrap_used, clippy::expect_used)]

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
    let visited: usize = pages.iter().map(|page| page.texts.len()).sum();
    assert!(visited > 64);
    assert_eq!(visited, 97);
    let tail = pages.last().unwrap();
    assert!(!tail.more);
    assert!(host.replay(&noop_refresh()) == *tail);
    let selected = host.replay(&select_event(visited as u32 - 1));
    assert_eq!(&selected.commit, tail.texts.last().unwrap());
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
        page.texts
            .iter()
            .position(|item| item == target)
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
            "key": i + 1, "ns": ns, "start": page.start, "count": page.texts.len(),
            "rank_on_page": page.texts.iter().position(|s| s == target).map(|p| p + 1),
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
    let selected = index.or_else(|| (!pages[0].texts.is_empty()).then_some(0));
    let commit = selected.map(|i| host.replay(&select_event(i)).commit);
    let commit_match = index.map(|_| commit.as_deref() == Some(target));
    let first_difference = frames
        .iter()
        .zip(cold)
        .position(|(a, b)| a.texts != b.texts)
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
            "visited": pages.iter().map(|p| p.texts.len()).sum::<usize>(), "rank": retyped_rank,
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
        texts: vec![marker.into()],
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

fn prime(host: &HostHandle, keys: &[u8], target: &str) {
    let frame = type_keys(host.0, keys);
    // SAFETY: the frame still belongs to the live host and no event intervened.
    let first = unsafe { ReplayPage::copy_from(frame) };
    let pages = host.all_pages(first);
    let index = position(&pages, target).expect("missing setup candidate");
    check_setup_commit(&host.replay(&select_event(index)).commit, target, index);
}

fn learn_once(host: &HostHandle, keys: &[u8], selection: &str) {
    // SAFETY: the host and isolated learning directory are alive for both calls.
    assert_eq!(
        unsafe { lx_host_set_learning_enabled(host.0, 1) },
        LxStatus::Ok
    );
    prime(host, keys, selection);
    assert_eq!(unsafe { lx_host_persist(host.0) }, LxStatus::Ok);
}

#[test]
#[ignore = "requires explicit LINGXI_ACCURACY_DICT with base.lx and domain.lx"]
fn archived_dictionary_replay() {
    let root = archive_path();
    let root = root.as_path();
    for file in ["base.lx", "domain.lx"] {
        assert!(root.join(file).is_file(), "missing {file}");
    }
    let name = "fu ni qi shou gao";
    let phrase = "dao shi wo tong zhi ni";
    for domain in [false, true] {
        for scheme in 0..=BuiltinDoublePinyin::ALL.len() {
            let archive = Archive {
                root,
                domain,
                scheme,
            };
            for (case, reading, target) in [
                ("name", name, "伏尼契手稿"),
                ("time", phrase, "到时我通知你"),
                ("contrast", phrase, "倒是我通知你"),
                ("mentor", "dao shi", "导师"),
                ("taoist", "dao shi", "道士"),
            ] {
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
                        ("same_reading", phrase, "倒是我通知你"),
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
        .expect("set LINGXI_ACCURACY_DICT to a verified archive")
        .into()
}

fn join_pages(archive: &Archive, prefix: &str, selection: &str, reading: &str) -> Vec<ReplayPage> {
    let host = archive.open(None);
    if !prefix.is_empty() {
        prime(&host, &archive.keys(prefix), selection);
    }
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
    pages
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
                        .flat_map(|page| &page.texts)
                        .filter(|text| *text == target)
                        .count();
                    assert_eq!(count, 1, "domain={domain} scheme={scheme} prefix={prefix}");
                }
                if prefix.is_empty() || cfg!(feature = "limit-prefix-join") {
                    assert_eq!((time, contrast), (Some(0), Some(1)));
                } else if selection == "你" {
                    assert_eq!(contrast, Some(0));
                    assert!(time.is_some_and(|index| index <= 3));
                }
            }
        }
    }
}

#[test]
#[ignore = "requires explicit LINGXI_ACCURACY_DICT with base.lx and domain.lx"]
fn short_join_remains_first() {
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
            let pages = join_pages(&archive, prefix, selection, tail);
            assert_eq!(
                position(&pages, expected),
                Some(0),
                "domain={domain} prefix={prefix}"
            );
        }
    }
}
