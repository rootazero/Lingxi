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
fn repeated_head_keeps_history_and_challenger_votes() {
    let choices = [
        target("豪", "hao"),
        target("好", "hao"),
        target("号", "hao"),
    ];
    let mut prefs = SelectionPreferences::default();
    for (tick, index, threshold) in [(1, 0, 1), (2, 1, 1), (3, 2, 2), (4, 1, 2)] {
        vote(&mut prefs, &choices[index], &choices, tick, threshold);
    }
    assert_eq!(winner(&prefs, &choices).as_deref(), Some("好"));
    assert_eq!(prefs.query(&[choices[0].syllables.clone()]).len(), 2);
    vote(&mut prefs, &choices[2], &choices, 5, 2);
    assert_eq!(winner(&prefs, &choices).as_deref(), Some("号"));
}

#[test]
fn passive_intent_cannot_update_eviction_order() {
    let choice = target("豪", "hao");
    let choices = [choice.clone()];
    let mut prefs = SelectionPreferences::default();
    vote(&mut prefs, &choice, &choices, 1, 1);
    let passive = ActiveSelection::for_intent(
        SelectionIntent::Passive,
        choice,
        context(&prefs, &choices),
        SelectionThreshold::default(),
    );
    assert!(passive.is_none());
    assert_eq!(prefs.rows()[0].last_explicit_tick, 1);
}

#[test]
fn pending_vote_survives_a_changed_round_tick_without_a_competing_win() {
    let choices = [target("先", "xian"), target("西安", "xi an")];
    let mut prefs = SelectionPreferences::default();
    vote(&mut prefs, &choices[0], &choices, 1, 1);
    vote(&mut prefs, &choices[1], &choices, 2, 2);
    vote(&mut prefs, &choices[1], &choices[1..], 3, 2);
    assert_eq!(winner(&prefs, &choices).as_deref(), Some("西安"));
}

#[test]
fn undated_preference_is_eligible_on_load() {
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
fn threshold_accepts_off_through_four_only() {
    assert!(SelectionThreshold::try_from(0).unwrap().is_off());
    assert!(SelectionThreshold::try_from(5).is_err());
    assert!(SelectionThreshold::try_from(u32::MAX).is_err());
    assert_eq!(SelectionThreshold::default().get(), 2);
}

#[test]
fn tied_history_survives_loading_in_either_order() {
    for tick in [7, u32::MAX] {
        let key = target("好", "hao").syllables;
        let mut prefs = SelectionPreferences::default();
        for (text, role) in [
            ("豪", PreferenceRole::Established),
            ("好", PreferenceRole::History),
        ] {
            prefs.load(PreferenceRow {
                syllables: key.clone(),
                text: text.into(),
                role,
                count: 0,
                round_tick: 0,
                established_tick: tick,
                last_explicit_tick: tick,
            });
        }
        let before = prefs.query(std::slice::from_ref(&key));
        assert_eq!(
            before
                .iter()
                .map(|p| p.target.text.as_str())
                .collect::<Vec<_>>(),
            ["好", "豪"]
        );
        let mut reversed = SelectionPreferences::default();
        for row in prefs.rows().into_iter().rev() {
            reversed.load(row);
        }
        for loaded in [&mut prefs, &mut reversed] {
            assert_eq!(loaded.finish_load(), 0);
            assert_eq!(loaded.query(std::slice::from_ref(&key)), before);
        }

        let other = target("你", "ni");
        vote(
            &mut prefs,
            &other,
            std::slice::from_ref(&other),
            u32::MAX,
            1,
        );
        let readings = [key, other.syllables];
        let after = prefs.query(&readings);
        assert_eq!(
            after
                .iter()
                .map(|p| p.target.text.as_str())
                .collect::<Vec<_>>(),
            ["你", "好", "豪"]
        );
        let mut reopened = SelectionPreferences::default();
        for row in prefs.rows() {
            reopened.load(row);
        }
        assert_eq!(reopened.finish_load(), 0);
        assert_eq!(reopened.query(&readings), after);
    }
}
