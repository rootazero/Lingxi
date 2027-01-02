#![allow(clippy::unwrap_used, clippy::expect_used)]

use engine::utilities::{
    CalculatorError, DateTimeSnapshot, ToolKind, UtilityConfig, UtilityContext, UtilityEvent,
    UtilitySession, date_candidates, evaluate, numeral_candidates,
};

fn snapshot() -> DateTimeSnapshot {
    DateTimeSnapshot {
        year: 2026,
        month: 11,
        day: 10,
        weekday: 2,
        hour: 15,
        minute: 52,
        second: 9,
        timezone: "Asia/Shanghai".into(),
    }
}

#[test]
fn date_time_aliases_are_exact_and_keep_l1_first_contract() {
    let snapshot = snapshot();
    assert_eq!(
        date_candidates("riqi", &snapshot),
        ["2026年11月10日", "2026-11-10"]
    );
    assert_eq!(
        date_candidates("rq", &snapshot),
        ["2026年11月10日", "2026-11-10"]
    );
    assert_eq!(date_candidates("shijian", &snapshot), ["15:52", "15:52:09"]);
    assert_eq!(date_candidates("sj", &snapshot), ["15:52", "15:52:09"]);
    assert_eq!(date_candidates("xingqi", &snapshot), ["星期二", "周二"]);
    assert!(date_candidates("riqiabc", &snapshot).is_empty());
    let mut invalid = snapshot;
    invalid.weekday = 0;
    assert!(date_candidates("riqi", &invalid).is_empty());
}

#[test]
fn host_clock_only_republishes_changed_inline_candidates() {
    let mut engine = engine::Engine::new(
        engine::Base::from_dictionary(engine::testkit::user_dictionary(&[("你", "ni")])),
        engine::EngineConfig::new(engine::InputScheme::QuanPin),
    );
    let mut session = UtilitySession::new();
    let context = UtilityContext {
        now_ms: 1,
        target_token: 7,
        secure: false,
    };
    session.process(
        &mut engine,
        UtilityEvent::Configure(UtilityConfig {
            dates_enabled: true,
            v_shortcuts_enabled: false,
        }),
        context,
    );
    for ch in b"ni" {
        engine.handle(engine::KeyEvent::Char(*ch));
    }
    session.finish_input(&mut engine, context);
    let before = engine.frame().candidates;
    assert!(!before.is_empty());
    assert_eq!(
        session.process_host_clock(&mut engine, &snapshot(), context),
        Some(false)
    );
    assert_eq!(engine.frame().candidates, before);
    for other in [
        UtilityContext {
            target_token: 8,
            ..context
        },
        UtilityContext {
            secure: true,
            ..context
        },
    ] {
        assert_eq!(
            session.process_host_clock(&mut engine, &snapshot(), other),
            None
        );
    }
    engine.handle(engine::KeyEvent::Escape);
    for ch in b"sj" {
        engine.handle(engine::KeyEvent::Char(*ch));
    }
    session.finish_input(&mut engine, context);
    let mut changed = snapshot();
    changed.second += 1;
    assert_eq!(
        session.process_host_clock(&mut engine, &changed, context),
        Some(true)
    );
    assert_eq!(
        session.process_host_clock(&mut engine, &changed, context),
        Some(false)
    );
    let visible = engine.frame().candidates;
    session.freeze_inline();
    assert_eq!(
        session.process_host_clock(&mut engine, &snapshot(), context),
        Some(false)
    );
    assert_eq!(engine.frame().candidates, visible);
}

#[test]
fn date_token_freezes_across_snapshot_changes_and_rejects_stale_targets() {
    let mut engine = engine::Engine::new(
        engine::Base::from_dictionary(engine::testkit::user_dictionary(&[("你", "ni")])),
        engine::EngineConfig::new(engine::InputScheme::QuanPin),
    );
    let mut session = UtilitySession::new();
    let context = UtilityContext {
        now_ms: 1,
        target_token: 7,
        secure: false,
    };
    session.process(
        &mut engine,
        UtilityEvent::Configure(UtilityConfig {
            dates_enabled: true,
            v_shortcuts_enabled: false,
        }),
        context,
    );
    session.process(&mut engine, UtilityEvent::Open(ToolKind::DateTime), context);
    let first = session.process(&mut engine, UtilityEvent::DateTime(snapshot()), context);
    session.process(
        &mut engine,
        UtilityEvent::Search("riqi".to_owned()),
        context,
    );
    let first_item = first.utility.items.first();
    assert!(
        first_item.is_none(),
        "date search is explicit and should be refreshed after query"
    );
    let first = session.process(
        &mut engine,
        UtilityEvent::Search("riqi".to_owned()),
        context,
    );
    let first_item = first.utility.items.first().unwrap().clone();

    session.process(&mut engine, UtilityEvent::Freeze, context);
    let mut changed = snapshot();
    changed.day = 11;
    changed.weekday = 3;
    let frozen = session.process(
        &mut engine,
        UtilityEvent::DateTime(changed.clone()),
        context,
    );
    assert_eq!(
        frozen.utility.items.first().unwrap().item.text,
        first_item.item.text
    );
    assert_eq!(
        frozen.utility.items.first().unwrap().token,
        first_item.token
    );
    let selected = session.process(&mut engine, UtilityEvent::Select(first_item.token), context);
    assert_eq!(
        selected.commit.as_ref().map(|plan| plan.text.as_str()),
        Some("2026年11月10日")
    );

    session.process(&mut engine, UtilityEvent::Refresh, context);
    let changed_frame = session.process(&mut engine, UtilityEvent::DateTime(changed), context);
    assert_eq!(
        changed_frame.utility.items.first().unwrap().item.text,
        "2026年11月11日"
    );
    assert!(
        session
            .process(&mut engine, UtilityEvent::Select(first_item.token), context,)
            .commit
            .is_none()
    );
    session.process(
        &mut engine,
        UtilityEvent::Search("riqi".to_owned()),
        context,
    );
    let refreshed = session.process(
        &mut engine,
        UtilityEvent::TargetChanged(8),
        UtilityContext {
            target_token: 8,
            ..context
        },
    );
    assert!(
        session
            .process(
                &mut engine,
                UtilityEvent::Select(first_item.token),
                UtilityContext {
                    target_token: 8,
                    ..UtilityContext::default()
                },
            )
            .commit
            .is_none()
    );
    assert!(refreshed.utility.items.is_empty());
}
#[test]
fn bare_v_space_opens_the_toolbar_only_for_quanpin() {
    let mut engine = engine::Engine::new(
        engine::Base::from_dictionary(engine::testkit::user_dictionary(&[("你", "ni")])),
        engine::EngineConfig::new(engine::InputScheme::QuanPin),
    );
    let mut session = UtilitySession::new();
    let context = UtilityContext::default();
    session.process(
        &mut engine,
        UtilityEvent::Configure(UtilityConfig {
            dates_enabled: false,
            v_shortcuts_enabled: true,
        }),
        context,
    );
    session.process(
        &mut engine,
        UtilityEvent::Input {
            event: engine::KeyEvent::Char(b'v'),
            selection_intent: engine::SelectionIntent::Passive,
        },
        context,
    );
    let opened = session.process(
        &mut engine,
        UtilityEvent::Input {
            event: engine::KeyEvent::Space,
            selection_intent: engine::SelectionIntent::Passive,
        },
        context,
    );
    assert_eq!(opened.utility.mode, engine::utilities::UtilityMode::Tool);
    assert!(engine.keys().is_empty());
    assert!(opened.frame.commit.is_none());

    let mut other = engine::Engine::new(
        engine::Base::from_dictionary(engine::testkit::user_dictionary(&[("你", "ni")])),
        engine::EngineConfig::new(engine::InputScheme::by_name("xiaohe").unwrap()),
    );
    let mut other_session = UtilitySession::new();
    other_session.process(
        &mut other,
        UtilityEvent::Configure(UtilityConfig {
            dates_enabled: false,
            v_shortcuts_enabled: true,
        }),
        context,
    );
    other_session.process(
        &mut other,
        UtilityEvent::Input {
            event: engine::KeyEvent::Char(b'v'),
            selection_intent: engine::SelectionIntent::Passive,
        },
        context,
    );
    let other_frame = other_session.process(
        &mut other,
        UtilityEvent::Input {
            event: engine::KeyEvent::Space,
            selection_intent: engine::SelectionIntent::Passive,
        },
        context,
    );
    assert_eq!(
        other_frame.utility.mode,
        engine::utilities::UtilityMode::Closed
    );
}

#[test]
fn calculator_obeys_precedence_and_rejects_division_by_zero() {
    assert_eq!(
        evaluate("v1+2*3").map(|value| value.text),
        Ok(String::from("7"))
    );
    assert!(matches!(
        evaluate("1/0"),
        Err(CalculatorError::DivisionByZero)
    ));
    let result = evaluate("1/3").unwrap();
    assert_eq!(result.text, "0.333333333333");
    assert!(result.approximate);
}

#[test]
fn numerals_provide_exact_financial_and_general_chinese_forms() {
    let calculation = evaluate("v12345.67").unwrap();
    assert_eq!(
        calculation.financial.as_deref(),
        Some("壹万贰仟叁佰肆拾伍元陆角柒分")
    );
    assert_eq!(
        calculation.chinese.as_deref(),
        Some("一万二千三百四十五点六七")
    );

    assert_eq!(
        numeral_candidates("v12345.67").unwrap(),
        ["壹万贰仟叁佰肆拾伍元陆角柒分", "一万二千三百四十五点六七"]
    );
}

#[test]
fn invalid_or_overlong_calculations_are_errors_without_old_result_fallback() {
    assert!(matches!(evaluate("1/"), Err(CalculatorError::Incomplete)));
    assert!(matches!(
        evaluate(&"1".repeat(257)),
        Err(CalculatorError::TooLong)
    ));
    assert!(matches!(evaluate("1+"), Err(CalculatorError::Incomplete)));
}

#[test]
fn typed_date_is_in_normal_visible_candidates_after_l1() {
    let learner = engine::testkit::FakeLearner::default();
    let log = learner.log.clone();
    let mut engine = engine::Engine::new(
        engine::Base::from_dictionary(engine::testkit::user_dictionary(&[("日期", "ri qi")])),
        engine::EngineConfig::new(engine::InputScheme::QuanPin),
    )
    .with_learner(Box::new(learner));
    let mut session = UtilitySession::new();
    let context = UtilityContext {
        target_token: 7,
        ..UtilityContext::default()
    };
    session.process(
        &mut engine,
        UtilityEvent::Configure(UtilityConfig {
            dates_enabled: true,
            v_shortcuts_enabled: true,
        }),
        context,
    );
    session.process(&mut engine, UtilityEvent::DateTime(snapshot()), context);
    let mut update = Default::default();
    for ch in b"riqi" {
        update = session.process(
            &mut engine,
            UtilityEvent::Input {
                event: engine::KeyEvent::Char(*ch),
                selection_intent: engine::SelectionIntent::Passive,
            },
            context,
        );
    }
    let visible: Vec<_> = update
        .frame
        .candidates
        .iter()
        .map(|c| engine.resolve(&c.text).to_owned())
        .collect();
    assert_eq!(&visible[..3], &["日期", "2026年11月10日", "2026-11-10"]);
    let selected = session.process(
        &mut engine,
        UtilityEvent::Input {
            event: engine::KeyEvent::Select(1),
            selection_intent: engine::SelectionIntent::Explicit,
        },
        context,
    );
    assert_eq!(
        selected.commit.as_ref().map(|p| p.text.as_str()),
        Some("2026年11月10日")
    );
    assert!(selected.frame.commit.is_none());
    assert!(engine.keys().is_empty());
    assert!(!engine.persist_hint());
    assert!(
        log.commits().is_empty(),
        "utility selection must never call Learner::on_commit"
    );
}

#[test]
fn typed_v_expression_selects_plan_and_enter_preserves_raw() {
    for enter in [false, true] {
        let mut engine = engine::Engine::new(
            engine::Base::from_dictionary(engine::testkit::user_dictionary(&[("你", "ni")])),
            engine::EngineConfig::new(engine::InputScheme::QuanPin),
        );
        let mut session = UtilitySession::new();
        let context = UtilityContext {
            target_token: 7,
            ..UtilityContext::default()
        };
        session.process(
            &mut engine,
            UtilityEvent::Configure(UtilityConfig {
                dates_enabled: true,
                v_shortcuts_enabled: true,
            }),
            context,
        );
        let mut update = Default::default();
        for ch in b"v1+2*3" {
            update = session.process(
                &mut engine,
                UtilityEvent::Input {
                    event: engine::KeyEvent::Char(*ch),
                    selection_intent: engine::SelectionIntent::Passive,
                },
                context,
            );
        }
        assert_eq!(engine.resolve(&update.frame.candidates[0].text), "7");
        let selected = session.process(
            &mut engine,
            UtilityEvent::Input {
                event: if enter {
                    engine::KeyEvent::Enter
                } else {
                    engine::KeyEvent::Space
                },
                selection_intent: engine::SelectionIntent::Passive,
            },
            context,
        );
        assert_eq!(
            selected.commit.as_ref().map(|p| p.text.as_str()),
            Some(if enter { "v1+2*3" } else { "7" })
        );
        assert!(selected.frame.commit.is_none());
        assert!(!engine.persist_hint());
    }
}
