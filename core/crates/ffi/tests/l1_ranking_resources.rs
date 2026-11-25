//! Opt-in production-resource acceptance through the public C ABI.
//! Only user-reported probes are expectations; all learning files are test-owned.
#![allow(clippy::unwrap_used, clippy::expect_used)]

#[allow(unused_imports)]
mod ai_host_support;
mod l1_resource_support;

use ffi::abi::*;
use l1_resource_support::{Host, resources};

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
                    .unwrap_or_else(|| panic!("scheme={scheme}, keys={keys}: {candidates:?}"));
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
    // Exercise two-vote hysteresis explicitly; the product default is one vote.
    let host = Host::new(&resources, dir.path(), 0);
    host.set_selection_threshold(2);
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
    host.set_selection_threshold(2);
    let items = host.feed("irdc");
    assert_eq!(
        items[0].text, "传到",
        "full pinyin and Xiaohe share the persisted canonical winner"
    );
    host.choose(&items, "传道", true);
    host.persist();
    drop(host);
    let host = Host::new(&resources, dir.path(), 0);
    host.set_selection_threshold(2);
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
