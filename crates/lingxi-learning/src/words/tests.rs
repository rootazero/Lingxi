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
    words.apply_visibility(&counts, 1, &LearnerConfig::default(), &mut interner);
    (interner, words, counts)
}

#[test]
fn maintenance_replaces_delta_ids_and_then_is_unchanged() {
    let (mut interner, mut words, _) = setup(&[("豪的", "hao de")]);
    assert_eq!(words.epoch(), 0);
    assert!(
        words
            .maintain_snapshot(&mut interner, |_| 2.0, 0.05)
            .unwrap()
    );
    assert_eq!(words.epoch(), 1);
    assert_eq!(words.dict().unwrap().text(0), Some("豪的"));
    assert!(
        !words
            .maintain_snapshot(&mut interner, |_| 2.0, 0.05)
            .unwrap()
    );
    assert_eq!(words.epoch(), 1);
}

#[test]
fn failed_maintenance_preserves_snapshot_delta_tombstones_and_epoch() {
    let (mut interner, mut words, mut counts) = setup(&[("豪的", "hao de")]);
    words
        .maintain_snapshot(&mut interner, |_| 2.0, 0.05)
        .unwrap();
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
    words.apply_visibility(&counts, 2, &LearnerConfig::default(), &mut interner);
    let epoch = words.epoch();
    let specs = [SyllableSpec::exact(119), SyllableSpec::exact(58)];
    let visible = words.lookup_delta(&specs, &interner);
    assert_eq!(visible.len(), 1);
    let delta = words.delta.slots.clone();
    let tombstones = words.tombstones.clone();
    let result = words.maintain_with(
        &mut interner,
        |_| 2.0,
        0.05,
        |entries| {
            assert_eq!(entries[0].text, "好哒");
            Err(lingxi_dict::Error::Empty)
        },
    );
    assert!(matches!(result, Err(lingxi_dict::Error::Empty)));
    assert_eq!(words.lookup_delta(&specs, &interner), visible);
    assert_eq!(
        interner.text(words.delta_key(visible[0]).unwrap().text),
        Some("好哒")
    );
    assert_eq!(words.delta.slots, delta);
    assert_eq!(words.tombstones, tombstones);
    assert_eq!(words.epoch(), epoch);
    assert_eq!(words.dict().unwrap().text(0), Some("豪的"));
    assert!(!words.snapshot_visible(0));
    assert_eq!(words.delta.keys().count(), 1);
    assert!(
        words
            .maintain_snapshot(&mut interner, |_| 2.0, 0.05)
            .unwrap(),
        "failure remains retryable"
    );
    assert_eq!(words.dict().unwrap().text(0), Some("好哒"));
}

#[test]
fn hiding_and_maintaining_empty_snapshot_keeps_source_word() {
    let (mut interner, mut words, _) = setup(&[("豪的", "hao de")]);
    words
        .maintain_snapshot(&mut interner, |_| 2.0, 0.05)
        .unwrap();
    words.mark_if_changed(|_| 0.0, 0.05, &interner);
    assert!(words.has_visible());
    assert_eq!(words.dict().unwrap().text(0), Some("豪的"));
    assert!(words.apply_visibility(
        &Counts::default(),
        1,
        &LearnerConfig::default(),
        &mut interner
    ));
    assert!(!words.has_visible());
    let epoch = words.epoch();
    assert!(
        words
            .maintain_snapshot(&mut interner, |_| 2.0, 0.05)
            .unwrap()
    );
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
    words.apply_visibility(&counts, 1, &LearnerConfig::default(), &mut interner);
    assert_eq!(words.delta.keys().count(), 1);
    words
        .maintain_snapshot(&mut interner, |_| 2.0, 0.05)
        .unwrap();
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
    words
        .maintain_snapshot(&mut interner, |_| 2.0, 0.05)
        .unwrap();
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
        words.apply_visibility(&counts, tick, &config, &mut interner);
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

#[test]
fn failed_maintenance_with_pending_visibility_keeps_old_view_until_retry() {
    let (mut interner, mut words, _) = setup(&[("豪的", "hao de"), ("好哒", "hao da")]);
    words
        .maintain_snapshot(&mut interner, |_| 2.0, 0.05)
        .unwrap();
    let hidden = interner.get("豪的").unwrap();
    words.mark_if_changed(|id| if id == hidden { 0.0 } else { 2.0 }, 0.05, &interner);
    let epoch = words.epoch();
    let old = words
        .dict()
        .unwrap()
        .find(
            &[syllable_id("hao").unwrap(), syllable_id("de").unwrap()],
            "豪的",
        )
        .unwrap();
    let result = words.maintain_with(
        &mut interner,
        |id| if id == hidden { 0.0 } else { 2.0 },
        0.05,
        |entries| {
            assert_eq!(entries.len(), 1);
            assert_eq!(entries[0].text, "好哒");
            Err(lingxi_dict::Error::Empty)
        },
    );
    assert!(matches!(result, Err(lingxi_dict::Error::Empty)));
    assert_eq!(words.epoch(), epoch);
    assert!(words.snapshot_visible(old));
    assert_eq!(words.dict().unwrap().text(old), Some("豪的"));
    assert!(words.is_pending());
    assert_eq!(words.visible_len, 2);
    assert!(words.tombstones.is_empty());
    assert!(words.delta.is_empty());
    assert!(
        words
            .maintain_snapshot(
                &mut interner,
                |id| if id == hidden { 0.0 } else { 2.0 },
                0.05
            )
            .unwrap()
    );
    assert!(!words.is_pending());
    assert_eq!(words.visible_len, 1);
    assert_eq!(words.dict().unwrap().text(0), Some("好哒"));
    assert_ne!(words.epoch(), epoch);
    assert!(
        !words
            .maintain_snapshot(
                &mut interner,
                |id| if id == hidden { 0.0 } else { 2.0 },
                0.05
            )
            .unwrap()
    );
}
