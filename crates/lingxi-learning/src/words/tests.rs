use super::*;
use crate::counts::Heat;
use lingxi_engine::syllable_id;

fn setup(rows: &[(&str, &str)]) -> (Interner, UserWords, Counts) {
    let mut interner = Interner::default();
    let mut words = UserWords::default();
    let mut counts = Counts::default();
    for (text, names) in rows {
        let id = interner.intern(text).unwrap();
        words.insert(
            WordKey {
                text: id,
                syllables: names.split(' ').map(|n| syllable_id(n).unwrap()).collect(),
            },
            1,
        );
        counts.insert(
            id,
            Heat {
                heat: 2.0,
                last_tick: 1,
            },
        );
    }
    words.apply_visibility(&counts, 1, &LearnerConfig::default(), &interner);
    (interner, words, counts)
}

#[test]
fn maintenance_replaces_delta_ids_and_then_is_unchanged() {
    let (interner, mut words, _) = setup(&[("豪的", "hao de")]);
    assert_eq!(words.epoch(), 0);
    assert!(words.maintain_snapshot(&interner).unwrap());
    assert_eq!(words.epoch(), 1);
    assert_eq!(words.dict().unwrap().text(0), Some("豪的"));
    assert!(!words.maintain_snapshot(&interner).unwrap());
    assert_eq!(words.epoch(), 1);
}

#[test]
fn failed_maintenance_preserves_snapshot_delta_tombstones_and_epoch() {
    let (mut interner, mut words, mut counts) = setup(&[("豪的", "hao de")]);
    words.maintain_snapshot(&interner).unwrap();
    words.evict_over(0, |_| 0.0);
    let id = interner.intern("好哒").unwrap();
    words.insert(
        WordKey {
            text: id,
            syllables: vec![119, 58],
        },
        2,
    );
    counts.insert(
        id,
        Heat {
            heat: 2.0,
            last_tick: 2,
        },
    );
    words.apply_visibility(&counts, 2, &LearnerConfig::default(), &interner);
    let epoch = words.epoch();
    let result = words.maintain_with(&interner, |entries| {
        assert_eq!(entries[0].text, "好哒");
        Err(lingxi_dict::Error::Empty)
    });
    assert!(result.is_err());
    assert_eq!(words.epoch(), epoch);
    assert_eq!(words.dict().unwrap().text(0), Some("豪的"));
    assert!(!words.snapshot_visible(0));
    assert_eq!(words.delta.keys().count(), 1);
    assert!(
        words.maintain_snapshot(&interner).unwrap(),
        "failure remains retryable"
    );
    assert_eq!(words.dict().unwrap().text(0), Some("好哒"));
}

#[test]
fn hiding_and_maintaining_empty_snapshot_keeps_source_word() {
    let (interner, mut words, _) = setup(&[("豪的", "hao de")]);
    words.maintain_snapshot(&interner).unwrap();
    words.mark_if_changed(|_| 0.0, 0.05, &interner);
    assert!(words.has_visible());
    assert_eq!(words.dict().unwrap().text(0), Some("豪的"));
    assert!(words.apply_visibility(&Counts::default(), 1, &LearnerConfig::default(), &interner));
    assert!(!words.has_visible());
    let epoch = words.epoch();
    assert!(words.maintain_snapshot(&interner).unwrap());
    assert_eq!(words.epoch(), epoch, "no remaining visible ID is remapped");
    assert!(words.dict().is_none());
    assert_eq!(words.len(), 1);
}

#[test]
fn invalid_keys_never_enter_delta_or_snapshot() {
    let (mut interner, mut words, mut counts) = setup(&[("豪的", "hao de")]);
    for (text, syllables) in [("空", vec![]), ("怪", vec![9999]), ("长", vec![119; 9])] {
        let id = interner.intern(text).unwrap();
        counts.insert(
            id,
            Heat {
                heat: 2.0,
                last_tick: 1,
            },
        );
        words.insert(
            WordKey {
                text: id,
                syllables,
            },
            1,
        );
    }
    words.apply_visibility(&counts, 1, &LearnerConfig::default(), &interner);
    assert_eq!(words.delta.keys().count(), 1);
    words.maintain_snapshot(&interner).unwrap();
    assert_eq!(words.dict().unwrap().entries().count(), 1);
    assert!(!valid_word(&[119], ""));
}

#[test]
fn duplicate_insert_retains_creation_tick_and_distinguishes_pronunciation() {
    let (interner, mut words, _) = setup(&[("豪的", "hao de")]);
    let id = interner.get("豪的").unwrap();
    assert!(!words.insert(
        WordKey {
            text: id,
            syllables: vec![119, 63]
        },
        9
    ));
    assert_eq!(words.iter().map(|(_, tick)| tick).collect::<Vec<_>>(), [1]);
    assert!(words.insert(
        WordKey {
            text: id,
            syllables: vec![119, 67]
        },
        9
    ));
    assert_eq!(words.len(), 2);
}

#[test]
fn long_run_without_maintenance_keeps_source_slots_and_tombstones_bounded() {
    let config = LearnerConfig {
        max_user_words: 3,
        ..LearnerConfig::default()
    };
    let (mut interner, mut words, mut counts) =
        setup(&[("旧一", "hao de"), ("旧二", "hao da"), ("旧三", "hai de")]);
    words.maintain_snapshot(&interner).unwrap();
    for tick in 2..402 {
        let text = format!("新词{tick}");
        let id = interner.intern(&text).unwrap();
        words.insert(
            WordKey {
                text: id,
                syllables: vec![119, 63],
            },
            tick,
        );
        counts.insert(
            id,
            Heat {
                heat: 2.0,
                last_tick: tick,
            },
        );
        words.evict_over(config.max_user_words, |id| {
            counts.heat_now(id, tick, config.heat_half_life)
        });
        words.apply_visibility(&counts, tick, &config, &interner);
        assert!(words.len() <= 3);
        assert!(words.delta.keys().count() <= 3);
        assert!(words.delta.slots.len() <= 3);
        assert!(words.tombstones.len() <= 3);
        assert!(
            words
                .lookup_delta(
                    &[SyllableSpec::exact(119), SyllableSpec::exact(63)],
                    &interner
                )
                .into_iter()
                .any(|id| words.delta_key(id).unwrap().text == interner.get(&text).unwrap())
        );
    }
}
