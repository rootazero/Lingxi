#![allow(clippy::unwrap_used, clippy::expect_used)]
use engine::selection::selection_context;
use engine::{
    ActiveSelection, SelectionIntent, SelectionPreference, SelectionTarget, SelectionThreshold,
};
use learning::preferences::{PreferenceRole, PreferenceRow, SelectionPreferences};

fn target(text: &str, reading: &str) -> SelectionTarget {
    SelectionTarget {
        syllables: reading
            .split_whitespace()
            .map(|s| engine::syllable_id(s).unwrap())
            .collect(),
        text: text.into(),
    }
}

fn context(prefs: &SelectionPreferences, choices: &[SelectionTarget]) -> engine::SelectionContext {
    let readings: Vec<_> = choices.iter().map(|t| t.syllables.clone()).collect();
    selection_context(readings.clone(), &prefs.query(&readings), choices)
}

fn vote(
    prefs: &mut SelectionPreferences,
    choice: &SelectionTarget,
    choices: &[SelectionTarget],
    tick: u32,
    threshold: u32,
) {
    let selection = ActiveSelection::for_intent(
        SelectionIntent::Explicit,
        choice.clone(),
        context(prefs, choices),
        SelectionThreshold::try_from(threshold).unwrap(),
    )
    .unwrap();
    prefs.observe(&selection, tick);
}

fn winner(prefs: &SelectionPreferences, choices: &[SelectionTarget]) -> Option<String> {
    context(prefs, choices).winner.map(|p| p.target.text)
}

#[test]
fn thresholds_one_through_four() {
    let choice = target("豪", "hao");
    let choices = [choice.clone()];
    for threshold in 1..=4 {
        let mut prefs = SelectionPreferences::default();
        for tick in 1..threshold {
            vote(&mut prefs, &choice, &choices, tick, threshold);
            assert_eq!(winner(&prefs, &choices), None);
        }
        vote(&mut prefs, &choice, &choices, threshold, threshold);
        let stored = prefs.query(std::slice::from_ref(&choice.syllables));
        assert_eq!(stored.len(), 1);
        assert_eq!(stored[0].target.text, "豪");
        assert_eq!(stored[0].established_tick, threshold);
    }
}

#[test]
fn passive_is_not_a_vote() {
    let mut prefs = SelectionPreferences::default();
    let choice = target("豪", "hao");
    let choices = [choice.clone()];
    for tick in 1..=8 {
        let evidence = ActiveSelection::for_intent(
            SelectionIntent::Passive,
            choice.clone(),
            context(&prefs, &choices),
            SelectionThreshold::try_from(1).unwrap(),
        );
        if let Some(evidence) = evidence {
            prefs.observe(&evidence, tick);
        }
    }
    assert!(prefs.rows().is_empty());
}

#[test]
fn interleaved_votes_are_not_consecutive() {
    let a = target("好", "hao");
    let b = target("豪", "hao");
    let choices = [a.clone(), b.clone()];
    let mut prefs = SelectionPreferences::default();
    vote(&mut prefs, &a, &choices, 1, 2);
    vote(&mut prefs, &a, &choices, 2, 2);
    vote(&mut prefs, &b, &choices, 3, 2);
    vote(&mut prefs, &a, &choices, 4, 2);
    assert_eq!(winner(&prefs, &choices).as_deref(), Some("好"));
    vote(&mut prefs, &b, &choices, 5, 2);
    assert_eq!(winner(&prefs, &choices).as_deref(), Some("豪"));
    vote(&mut prefs, &a, &choices, 6, 2);
    assert_eq!(winner(&prefs, &choices).as_deref(), Some("豪"));
    vote(&mut prefs, &a, &choices, 7, 2);
    assert_eq!(winner(&prefs, &choices).as_deref(), Some("好"));
}

#[test]
fn both_old_winners_need_a_new_round() {
    let a = target("先", "xian");
    let b = target("西安", "xi an");
    let choices = [a.clone(), b.clone()];
    let mut prefs = SelectionPreferences::default();
    for tick in 1..=2 {
        vote(&mut prefs, &a, &choices, tick, 2);
    }
    for tick in 3..=4 {
        vote(&mut prefs, &b, &choices, tick, 2);
    }
    assert_eq!(winner(&prefs, &choices).as_deref(), Some("西安"));
    assert_eq!(
        prefs
            .query(&[a.syllables.clone(), b.syllables.clone()])
            .len(),
        2
    );
    vote(&mut prefs, &a, &choices, 5, 2);
    assert_eq!(winner(&prefs, &choices).as_deref(), Some("西安"));
    vote(&mut prefs, &a, &choices, 6, 2);
    assert_eq!(winner(&prefs, &choices).as_deref(), Some("先"));
    vote(&mut prefs, &b, &choices, 7, 2);
    assert_eq!(winner(&prefs, &choices).as_deref(), Some("先"));
    vote(&mut prefs, &b, &choices, 8, 2);
    assert_eq!(winner(&prefs, &choices).as_deref(), Some("西安"));
}

#[test]
fn recent_use_does_not_refresh_established_tick() {
    let choice = target("豪", "hao");
    let choices = [choice.clone()];
    let mut prefs = SelectionPreferences::default();
    vote(&mut prefs, &choice, &choices, 1, 1);
    vote(&mut prefs, &choice, &choices, 100, 1);
    assert_eq!(prefs.query(&[choice.syllables])[0].established_tick, 1);
}

#[test]
fn calendar_expiry_keeps_evidence_and_expires_at_day_thirty() {
    let choice = target("豪", "hao");
    let choices = [choice.clone()];
    let mut prefs = SelectionPreferences::default();
    vote(&mut prefs, &choice, &choices, 1, 1);
    prefs.set_day(0);
    assert_eq!(winner(&prefs, &choices).as_deref(), Some("豪"));
    prefs.set_day(29);
    assert_eq!(winner(&prefs, &choices).as_deref(), Some("豪"));
    prefs.set_day(30);
    assert_eq!(winner(&prefs, &choices), None);
    assert!(
        prefs
            .rows()
            .iter()
            .any(|row| row.role == PreferenceRole::Established && row.text == "豪")
    );
}

#[test]
fn passive_refresh_revives_same_canonical_preference_without_creating_evidence() {
    let choice = target("豪", "hao");
    let choices = [choice.clone()];
    let mut prefs = SelectionPreferences::default();
    vote(&mut prefs, &choice, &choices, 1, 1);
    prefs.set_day(0);
    prefs.set_day(30);
    assert_eq!(winner(&prefs, &choices), None);
    prefs.refresh_passive(&choice.syllables, &choice.text, 31);
    assert_eq!(winner(&prefs, &choices).as_deref(), Some("豪"));
    assert_eq!(prefs.rows().len(), 1);
}

#[test]
fn unknown_day_never_expires_and_day_rollback_is_clamped() {
    let choice = target("豪", "hao");
    let choices = [choice.clone()];
    let mut unknown = SelectionPreferences::default();
    vote(&mut unknown, &choice, &choices, 1, 1);
    unknown.set_day(0);
    unknown.set_day(30);
    unknown.set_day(1);
    assert_eq!(winner(&unknown, &choices), None);

    let mut no_day = SelectionPreferences::default();
    vote(&mut no_day, &choice, &choices, 1, 1);
    assert_eq!(winner(&no_day, &choices).as_deref(), Some("豪"));
    assert_eq!(no_day.rows().len(), 1);
}

#[test]
fn loaded_preference_uses_first_valid_day_as_its_baseline() {
    let choice = target("豪", "hao");
    let mut prefs = SelectionPreferences::default();
    prefs.load(PreferenceRow {
        syllables: choice.syllables.clone(),
        text: choice.text.clone(),
        role: PreferenceRole::Established,
        count: 0,
        round_tick: 0,
        established_tick: 5,
        last_explicit_tick: 5,
    });
    prefs.set_day(30);
    assert_eq!(winner(&prefs, &[choice]).as_deref(), Some("豪"));
}
#[test]
fn selection_context_respects_eligible_readings() {
    let a = target("先", "xian");
    let b = target("西安", "xi an");
    let unrelated = target("豪", "hao");
    let stored = vec![
        SelectionPreference {
            target: a.clone(),
            established_tick: 8,
        },
        SelectionPreference {
            target: b.clone(),
            established_tick: 10,
        },
        SelectionPreference {
            target: unrelated,
            established_tick: 99,
        },
    ];
    let result = selection_context(
        vec![
            b.syllables.clone(),
            a.syllables.clone(),
            a.syllables.clone(),
        ],
        &stored,
        std::slice::from_ref(&a),
    );
    assert_eq!(result.readings.len(), 2);
    assert_eq!(result.round_tick, 10);
    assert_eq!(result.winner.unwrap().target.text, "先");
    let separated = selection_context(vec![b.syllables], &stored, &[a]);
    assert!(separated.winner.is_none());
}

#[test]
fn equal_tick_ties_are_stable_and_do_not_overflow() {
    let a = target("先", "xian");
    let b = target("西安", "xi an");
    let stored = vec![
        SelectionPreference {
            target: a.clone(),
            established_tick: u32::MAX,
        },
        SelectionPreference {
            target: b.clone(),
            established_tick: u32::MAX,
        },
    ];
    let keys = vec![a.syllables.clone(), b.syllables.clone()];
    let first = selection_context(keys.clone(), &stored, &[a.clone(), b.clone()]);
    let mut reversed = stored;
    reversed.reverse();
    let second = selection_context(keys, &reversed, &[b, a]);
    assert_eq!(first, second);
    assert_eq!(first.winner.unwrap().target.text, "西安");
}

#[test]
fn query_is_read_only_and_unrelated_keys_keep_their_votes() {
    let a = target("豪", "hao");
    let b = target("你", "ni");
    let mut prefs = SelectionPreferences::default();
    vote(&mut prefs, &a, std::slice::from_ref(&a), 1, 2);
    vote(&mut prefs, &b, std::slice::from_ref(&b), 2, 1);
    let before = prefs.rows();
    for _ in 0..10 {
        assert_eq!(
            winner(&prefs, std::slice::from_ref(&b)).as_deref(),
            Some("你")
        );
    }
    assert_eq!(prefs.rows(), before);
    vote(&mut prefs, &a, std::slice::from_ref(&a), 3, 2);
    assert_eq!(winner(&prefs, &[a]).as_deref(), Some("豪"));
}

#[test]
fn row_roundtrip_keeps_unfinished_votes() {
    let choice = target("豪", "hao");
    let choices = [choice.clone()];
    let mut prefs = SelectionPreferences::default();
    vote(&mut prefs, &choice, &choices, 1, 2);
    let mut reopened = SelectionPreferences::default();
    for row in prefs.rows() {
        reopened.load(row);
    }
    assert_eq!(reopened.finish_load(), 0);
    vote(&mut reopened, &choice, &choices, 2, 2);
    assert_eq!(winner(&reopened, &choices).as_deref(), Some("豪"));
    assert!(reopened.clear());
    assert!(reopened.rows().is_empty());
    assert!(!reopened.clear());
}

#[test]
fn fifth_challenger_does_not_evict_current_preference() {
    let a = target("好", "hao");
    let mut prefs = SelectionPreferences::default();
    vote(&mut prefs, &a, std::slice::from_ref(&a), 1, 1);
    let challengers = ["豪", "号", "浩", "耗", "郝"];
    for (i, text) in challengers.iter().enumerate() {
        let b = target(text, "hao");
        vote(&mut prefs, &b, &[a.clone(), b.clone()], i as u32 + 2, 4);
    }
    let rows = prefs.rows();
    assert_eq!(
        rows.iter()
            .filter(|r| r.role == PreferenceRole::Pending)
            .count(),
        4
    );
    assert!(
        !rows
            .iter()
            .any(|r| r.role == PreferenceRole::Pending && r.text == "豪")
    );
    assert_eq!(winner(&prefs, &[a]).as_deref(), Some("好"));
}

#[test]
fn admitting_key_4097_evicts_only_the_coldest_key() {
    let mut prefs = SelectionPreferences::default();
    let one = engine::syllable_id("jia").unwrap();
    let zero = engine::syllable_id("yi").unwrap();
    let keys: Vec<Vec<u16>> = (0..4097)
        .map(|i| {
            let width = if i == 4096 { 13 } else { 12 };
            (0..width)
                .map(|bit| if i & (1 << bit) == 0 { zero } else { one })
                .collect()
        })
        .collect();
    for (index, key) in keys.iter().enumerate() {
        let choice = SelectionTarget {
            syllables: key.clone(),
            text: "甲".repeat(key.len()),
        };
        vote(
            &mut prefs,
            &choice,
            std::slice::from_ref(&choice),
            index as u32 + 1,
            1,
        );
    }
    assert!(prefs.query(&[keys[0].clone()]).is_empty());
    assert_eq!(prefs.query(&[keys[1].clone()]).len(), 1);
    assert_eq!(prefs.query(&[keys[4096].clone()]).len(), 1);
    assert_eq!(prefs.rows().len(), 4096);
}

#[test]
fn threshold_rejects_unknown_values() {
    assert!(SelectionThreshold::try_from(0).is_err());
    assert!(SelectionThreshold::try_from(5).is_err());
    assert!(SelectionThreshold::try_from(u32::MAX).is_err());
    assert_eq!(SelectionThreshold::default().get(), 2);
}
