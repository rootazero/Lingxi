//! Acceptance fixtures for productive short phrases.
#![allow(clippy::unwrap_used, clippy::expect_used)]

#[allow(unused_imports)]
mod ai_host_support;
mod l1_resource_support;

use l1_resource_support::{Host, resources};
use serde_json::Value;
use std::collections::HashSet;

fn fixture(name: &str) -> Value {
    let path = format!("../../assets/eval/productive-phrases/{name}.json");
    let source = match name {
        "probes" => include_str!("../../../assets/eval/productive-phrases/probes.json"),
        "dev" => include_str!("../../../assets/eval/productive-phrases/dev.json"),
        "heldout" => include_str!("../../../assets/eval/productive-phrases/heldout.json"),
        "negative" => include_str!("../../../assets/eval/productive-phrases/negative.json"),
        _ => panic!("unknown fixture {path}"),
    };
    serde_json::from_str(source).unwrap()
}

#[test]
fn fixture_manifest_is_identity_pinned() {
    let manifest: Value = serde_json::from_str(include_str!(
        "../../../assets/eval/productive-phrases/manifest.json"
    ))
    .unwrap();
    assert_eq!(manifest["schema"], "productive-short-phrase-v1");
    assert_eq!(
        manifest["source_head"],
        "c97073fab3fad2fe3e60239accb8441ba5bc3b37"
    );
    for name in ["probes.json", "dev.json", "heldout.json", "negative.json"] {
        let hash = manifest["files"][name].as_str().unwrap();
        assert_eq!(hash.len(), 64, "invalid hash for {name}");
        assert!(
            hash.chars().all(|value| value.is_ascii_hexdigit()),
            "invalid hash for {name}"
        );
    }
}

#[test]
fn fixture_splits_are_frozen_and_family_disjoint() {
    let probes_value = fixture("probes");
    let probes = probes_value.as_array().unwrap();
    let probe_ids: HashSet<&str> = probes
        .iter()
        .map(|case| case["id"].as_str().unwrap())
        .collect();
    assert_eq!(
        probe_ids,
        HashSet::from([
            "already-input",
            "not-input",
            "already-corrected",
            "not-corrected",
            "already-present",
            "currently-overtime",
        ])
    );

    let dev_value = fixture("dev");
    let heldout_value = fixture("heldout");
    let negative_value = fixture("negative");
    let dev = dev_value.as_array().unwrap();
    let heldout = heldout_value.as_array().unwrap();
    let negative = negative_value.as_array().unwrap();
    assert!(dev.len() >= 20, "dev fixture too small: {}", dev.len());
    assert!(
        heldout.len() >= 20,
        "heldout fixture too small: {}",
        heldout.len()
    );
    assert!(
        negative.len() >= 20,
        "negative fixture too small: {}",
        negative.len()
    );

    let dev_families: HashSet<&str> = dev
        .iter()
        .map(|case| case["family"].as_str().unwrap())
        .collect();
    let heldout_families: HashSet<&str> = heldout
        .iter()
        .map(|case| case["family"].as_str().unwrap())
        .collect();
    assert!(dev_families.is_disjoint(&heldout_families));
    let dev_verbs: HashSet<&str> = dev
        .iter()
        .map(|case| case["main_verb"].as_str().unwrap())
        .collect();
    let heldout_verbs: HashSet<&str> = heldout
        .iter()
        .map(|case| case["main_verb"].as_str().unwrap())
        .collect();
    assert!(dev_verbs.is_disjoint(&heldout_verbs));

    for case in probes
        .iter()
        .chain(dev.iter())
        .chain(heldout.iter())
        .chain(negative.iter())
    {
        for field in [
            "id",
            "family",
            "main_verb",
            "canonical_reading",
            "quanpin",
            "xiaohe",
        ] {
            assert!(
                case[field].as_str().is_some_and(|value| !value.is_empty()),
                "missing {field}: {case}"
            );
        }
        assert!(
            case["accepted_texts"]
                .as_array()
                .is_some_and(|values| !values.is_empty()),
            "missing accepted texts: {case}"
        );
        assert!(
            case["quanpin"]
                .as_str()
                .unwrap()
                .chars()
                .all(|value| value.is_ascii_lowercase()),
            "invalid full pinyin: {case}"
        );
        assert!(
            case["xiaohe"]
                .as_str()
                .unwrap()
                .chars()
                .all(|value| value.is_ascii_lowercase()),
            "invalid Xiaohe keys: {case}"
        );
    }
}

#[test]
fn fixture_keys_encode_the_declared_reading() {
    let scheme = pinyin::DoublePinyinScheme::builtin(pinyin::BuiltinDoublePinyin::Xiaohe).unwrap();
    let mut mismatches = Vec::new();
    for split in ["probes", "dev", "heldout", "negative"] {
        for case in fixture(split).as_array().unwrap() {
            let syllables: Vec<_> = case["canonical_reading"]
                .as_str()
                .unwrap()
                .split_whitespace()
                .collect();
            let encoded: Vec<u8> = syllables
                .iter()
                .flat_map(|syllable| {
                    scheme
                        .encode(pinyin::syllable_id(syllable).unwrap())
                        .unwrap()
                })
                .collect();
            let expected = String::from_utf8(encoded).unwrap();
            if case["quanpin"].as_str().unwrap() != syllables.concat()
                || case["xiaohe"].as_str().unwrap() != expected
            {
                mismatches.push(serde_json::json!({"split":split,"id":case["id"],"quanpin":syllables.concat(),"xiaohe":expected}));
            }
        }
    }
    assert!(
        mismatches.is_empty(),
        "XIAOHE_MISMATCHES={}",
        serde_json::to_string(&mismatches).unwrap()
    );
}

#[test]
fn real_resources_are_required_in_acceptance() {
    let result = l1_resource_support::require_real_resources(None, None, true);
    assert!(result.is_err(), "missing required resources must fail");
}

#[test]
#[ignore = "requires absolute LINGXI_L1_BASE/LINGXI_L1_DOMAIN resources"]
fn productive_probes_enter_the_first_l1_page_and_commit_exactly() {
    let resources = resources().expect(
        "real resources are required; set LINGXI_REQUIRE_REAL_RESOURCES=1 and provide LINGXI_L1_BASE/LINGXI_L1_DOMAIN",
    );
    let probes_value = fixture("probes");
    let probes = probes_value.as_array().unwrap();
    for (scheme, key_field) in [(0_u32, "quanpin"), (1_u32, "xiaohe")] {
        let first_keys = probes[0][key_field].as_str().unwrap();
        let baseline: Vec<String> = {
            let dir = tempfile::tempdir().unwrap();
            let host = Host::new(&resources, dir.path(), scheme);
            host.feed(first_keys)
                .into_iter()
                .take(5)
                .map(|candidate| candidate.text)
                .collect()
        };
        for (case_index, case) in probes.iter().enumerate() {
            let dir = tempfile::tempdir().unwrap();
            let host = Host::new(&resources, dir.path(), scheme);
            if case_index > 0 {
                let canary: Vec<String> = host
                    .feed(first_keys)
                    .into_iter()
                    .take(5)
                    .map(|candidate| candidate.text)
                    .collect();
                assert_eq!(
                    canary, baseline,
                    "case={} must start with cold learning state",
                    case["id"]
                );
                host.reset();
            }
            let keys = case[key_field].as_str().unwrap();
            let accepted = case["accepted_texts"].as_array().unwrap();
            let candidates = host.feed(keys);
            let accepted_text = accepted
                .iter()
                .map(|value| value.as_str().unwrap())
                .find(|text| {
                    candidates
                        .iter()
                        .take(5)
                        .any(|candidate| candidate.text == *text)
                })
                .unwrap_or_else(|| {
                    panic!(
                        "{case_id}: {keys} top5={:?}",
                        candidates
                            .iter()
                            .take(5)
                            .map(|candidate| &candidate.text)
                            .collect::<Vec<_>>(),
                        case_id = case["id"]
                    )
                });
            let committed = host.commit_text(&candidates, accepted_text, true);
            assert_eq!(
                committed, accepted_text,
                "scheme={scheme}, case={}",
                case["id"]
            );
            eprintln!(
                "L1_PRODUCTIVE scheme={scheme} case={} rank={} top5={:?} commit={committed}",
                case["id"],
                candidates
                    .iter()
                    .position(|candidate| candidate.text == accepted_text)
                    .unwrap()
                    + 1,
                candidates
                    .iter()
                    .take(5)
                    .map(|candidate| &candidate.text)
                    .collect::<Vec<_>>()
            );
        }
    }
}
